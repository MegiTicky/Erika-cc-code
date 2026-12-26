local revision = string.rep('a',40)
local root = '/f6f/f6f-v0.1.7/'
local current = root..'44/main/'..revision
local old = root..'11/main/'..revision
local newer = root..'12/main/'..revision
local mixed = root..'13/main/'..revision
local function setup(manifest)
    local called, requests = false, {}
    local env = setmetatable({http={},os={epoch=function() return 100 end},print=function() end},{__index=_G})
    env.load = function() return function(role,version,rev)
        assert(role=='main' and version=='f6f-v0.1.7' and rev==revision)
        called = true
    end end
    env.http.get = function(url)
        requests[#requests+1] = url
        if url:find('api.github.com',1,true) then return nil,'rate limit exceeded' end
        local body = url:match('/f6f%-main%-release%.txt$') and manifest or 'boot'
        return {readAll=function() return body end,close=function() end}
    end
    local ok,err = pcall(setfenv(assert(loadfile('f6fSetup.lua')),env))
    return ok,err,called,requests
end
local function boot(free)
    local entries, deleted, wrote = {}, {}, {}
    local function add(path,size,modified)
        entries[path]={size=size,modified=modified or 0,isDir=false}
        local parent=path:match('^(.*)/[^/]+$')
        while parent and parent~='' do
            entries[parent]=entries[parent] or {isDir=true,modified=0}
            parent=parent:match('^(.*)/[^/]+$')
        end
    end
    add(old..'/autoPilotF6F.lua',8192,1)
    add(newer..'/autoPilotF6F.lua',8192,2)
    add(mixed..'/autoPilotF6F.lua',8192,0)
    add(mixed..'/notes.csv',8192,0)
    add('/f6f_drop_100.csv',8192,0)
    add(root..'44/tail/'..revision..'/f6fRom.lua',8192,0)
    local fs={}
    fs.combine=function(a,b) return a..'/'..b end
    fs.exists=function(p) return entries[p]~=nil end
    fs.isDir=function(p) return entries[p] and entries[p].isDir end
    fs.list=function(p)
        local out={}
        for k in pairs(entries) do
            local parent,name=k:match('^(.*)/([^/]+)$')
            if parent==p then out[#out+1]=name end
        end
        return out
    end
    fs.attributes=function(p) return entries[p] end
    fs.getFreeSpace=function() return free end
    fs.getSize=function(p) return entries[p].size end
    fs.delete=function(p)
        deleted[#deleted+1]=p
        for k,v in pairs(entries) do
            if k==p or k:sub(1,#p+1)==p..'/' then entries[k]=nil; free=free+(v.size or 500) end
        end
    end
    fs.makeDir=function(p)
        if free<500 then error('Out of space') end
        free=free-500
        entries[p]={isDir=true,modified=0}
    end
    fs.open=function(p)
        return {write=function(s)
            free=free-math.max(500,#s)
            assert(free>=0,'Out of space')
            wrote[p]=s
        end,close=function() end}
    end
    local env=setmetatable({fs=fs, ship={getId=function() return 44 end},print=function() end,
        http={get=function() return {readAll=function() return 'return true' end,close=function() end} end},
        load=function() return function() end end,
        shell={run=function(path,role,version)
            assert(path==current..'/f6fRom.lua' and role=='main' and version=='f6f-v0.1.7')
            return true
        end}},{__index=_G})
    local ok,err=pcall(setfenv(assert(loadfile('f6fBoot.lua')),env),'main','f6f-v0.1.7',revision)
    return ok,err,entries,deleted,wrote
end
if arg[1]=='setup' or not arg[1] then
    local ok,err,called,requests=setup(revision..'\n')
    assert(ok and called,'Raw manifest must boot even when GitHub REST is rate-limited: '..tostring(err))
    assert(#requests==2 and not table.concat(requests):find('api.github.com',1,true))
    ok,err,called,requests=setup('not-a-commit')
    assert(not ok and not called and #requests==1 and tostring(err):find('Invalid F6F main release manifest',1,true))
end
if arg[1]=='boot' or not arg[1] then
    local ok,err,entries,deleted,wrote=boot(0)
    assert(ok,'Boot must reclaim old cache before making a directory: '..tostring(err))
    assert(deleted[1]==old and not entries[old], 'Evict the oldest eligible bundle first')
    assert(entries[newer] and entries[mixed..'/notes.csv'] and entries['/f6f_drop_100.csv'])
    assert(entries[root..'44/tail/'..revision..'/f6fRom.lua'] and wrote[current..'/autoPilotF6F.lua'])
    ok,err,entries,deleted=boot(20000)
    assert(ok and #deleted==0,'Do not evict when there is sufficient space: '..tostring(err))
end
print('F6F raw manifest and pressure-only cache cleanup checks passed')
