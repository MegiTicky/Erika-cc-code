"""Render a simulator HTML export to a GIF and a six-frame review image.

Usage: python f6fRender.py flight.html output.gif [--start 0] [--end 60]
Requires Pillow. Reads the embedded flight data without executing browser code.
"""

import argparse
import bisect
import json
import math
import re
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont


def render(source, destination, start, finish):
    page = source.read_text(encoding="utf-8")
    match = re.search(r'<script id="flight" type="application/json">(.*?)</script>', page, re.S)
    data = json.loads(match.group(1))
    traces = data["series"]
    finish = finish or max(max(s["samples"][-1][0], (s.get("bomb") or [[0]])[-1][0]) for s in traces)
    if finish <= start:
        raise ValueError("End must be later than start")
    colors = ["#8495a3", "#b99bff", "#6bd9bd"]
    bomb_colors = ["#e9a83a", "#fff0a1", "#ffca78"]
    font = ImageFont.truetype("arial.ttf", 15)
    heading = ImageFont.truetype("arialbd.ttf", 19)
    points = [p for s in traces for p in s["samples"] + s.get("bomb", []) if start <= p[0] <= finish]
    if not points:
        raise ValueError("No samples in selected interval")
    frames = []
    count = math.ceil((finish-start)*5)+1

    def current(samples, time):
        return samples[max(0,bisect.bisect_right([p[0] for p in samples], time)-1)]

    for frame in range(count):
        time = min(finish, start+frame/5)
        image = Image.new("RGB", (1100, 600), "#101820")
        draw = ImageDraw.Draw(image)
        draw.text((24, 18), "F6F  /  Aircraft and bomb trajectory", "#e7edf2", heading)
        draw.text((942, 18), f"{time:.2f} s", "#e7edf2", heading)
        if data.get("calibration"):
            draw.text((24,40),"Same-flight calibration · Independent validation pending","#ffcf68",font)
        for left, horizontal, vertical, title in [(52,4,2,"Elevation–distance"),(604,1,3,"Plan view  /  North up")]:
            top, width, height = 95, 450, 365
            draw.text((left,62),title,"#e7edf2",heading)
            xs, ys = [p[horizontal] for p in points], [p[vertical] for p in points]
            ys.append(data["target"][vertical-1])
            if horizontal == 1:
                xs.append(data["target"][0])
            xlow,xhigh,ylow,yhigh = min(xs)-15,max(xs)+15,min(ys)-15,max(ys)+15
            sx,sy = width/(xhigh-xlow),height/(yhigh-ylow)
            if horizontal == 1:
                sx=sy=min(sx,sy)
            xcenter,ycenter = (xhigh+xlow)/2,(yhigh+ylow)/2

            def position(p):
                x=left+width/2+(p[horizontal]-xcenter)*sx
                y=top+height/2+(p[vertical]-ycenter)*sy*(1 if horizontal==1 else -1)
                return x,y

            draw.rectangle((left,top,left+width,top+height),fill="#17232e",outline="#344758")
            for i in range(5):
                x=left+width*i/4
                draw.line((x,top,x,top+height),fill="#344758")
                draw.text((x-15,top+height+8),f"{xcenter+(x-left-width/2)/sx:.0f}","#b5c1cb",font)
                y=top+height*i/4
                draw.line((left,y,left+width,y),fill="#344758")
                value=ycenter+(y-top-height/2)/sy*(1 if horizontal==1 else -1)
                draw.text((left-42,y-7),f"{value:.0f}","#b5c1cb",font)
            draw.text((left+130,top+height+30),"World X (blocks)" if horizontal==1 else "Distance flown (blocks)","#b5c1cb",font)
            if horizontal==1:
                x,y=position([0,*data["target"]])
                radius=data["tolerance"]*sx
                draw.ellipse((x-radius,y-radius,x+radius,y+radius),outline="#ef7990",width=2)
                draw.text((x+8,y-24),"Target","#ef7990",font)
            for index,series in enumerate(traces):
                samples=series["samples"]
                color=colors[index%len(colors)]
                path=[position(p) for p in samples if start<=p[0]<=time]
                if len(path)>1:
                    draw.line(path,fill=color,width=3)
                p=current(samples,time)
                x,y=position(p)
                angle=math.radians((p[10] if len(p)>10 else p[6])+90 if horizontal==1 else -(p[9] if len(p)>9 else 0))
                def rotate(a,b):
                    return x+a*math.cos(angle)-b*math.sin(angle),y+a*math.sin(angle)+b*math.cos(angle)
                draw.polygon([rotate(12,0),rotate(-7,-4),rotate(-4,0),rotate(-7,4)],fill=color)
                draw.line([rotate(0,-9),rotate(0,9)],fill=color,width=3)
                for marker,label in [("dive","D"),("release","R"),("lowest","L")]:
                    mark=series.get("markers",{}).get(marker)
                    if mark is not None and samples[mark][0]<=time:
                        a,b=position(samples[mark])
                        draw.rectangle((a-3,b-3,a+3,b+3),fill=color)
                        draw.text((a+7,b-18-index*15),label,color,font)
                bomb=series.get("bomb",[])
                if bomb and time>=bomb[0][0]:
                    path=[position(p) for p in bomb if p[0]<=time]
                    if len(path)>1:
                        draw.line(path,fill=bomb_colors[index%len(bomb_colors)],width=3)
                    a,b=position(current(bomb,time))
                    draw.ellipse((a-4,b-4,a+4,b+4),fill=bomb_colors[index%len(bomb_colors)])
        for index,series in enumerate(traces):
            p=current(series["samples"],time)
            draw.text((24+index*550,540),f"{series['label']}   {p[7]}   Y {p[2]:.1f}   {p[5]:.1f} blocks/s",colors[index%len(colors)],font)
            bomb=series.get("bomb",[])
            if bomb and time>=bomb[-1][0] and series.get("miss") is not None:
                draw.text((24+index*550,565),f"Impact miss {series['miss']:.1f} blocks", bomb_colors[index%len(bomb_colors)],font)
            if time>series["samples"][-1][0]:
                draw.text((24+index*550,585),series.get("result", "Aircraft timeline ended"),colors[index%len(colors)],font)
        draw.text((24,510),"D  Dive entry       R  Release       L  Lowest recovery altitude", "#b5c1cb",font)
        frames.append(image.convert("P",palette=Image.Palette.ADAPTIVE))
    if destination.exists() or destination.with_suffix(".png").exists():
        raise FileExistsError(destination)
    frames[0].save(destination,save_all=True,append_images=frames[1:],duration=200,loop=0)
    review=Image.new("RGB",(1100,900))
    for index in range(6):
        image=frames[round(index*(len(frames)-1)/5)].convert("RGB").resize((550,300))
        review.paste(image,(index%2*550,index//2*300))
    review.save(destination.with_suffix(".png"))
    print(f"Rendered {len(frames)} frames to {destination}")


if __name__ == "__main__":
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source",type=Path)
    parser.add_argument("destination",type=Path)
    parser.add_argument("--start",type=float,default=0)
    parser.add_argument("--end",type=float)
    args=parser.parse_args()
    render(args.source,args.destination,args.start,args.end)
