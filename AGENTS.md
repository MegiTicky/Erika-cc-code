# Workspace Deployment Notes

## ComputerCraft Targets

- Local test computer 19: `C:\Users\lauya\curseforge\minecraft\Instances\JPCreate2.5\saves\world\computercraft\computer\19`
- Live server computer 3: `\\SERVER\JPserver 3.7.4  (5)\world\computercraft\computer\3`

When deploying ComputerCraft code, verify the target path before editing and
compare source and target hashes after deployment. Keep runtime state, logs,
loadouts, and scoreboard data unchanged unless the task explicitly requests it.

## Test modes

Keep test modes focused on the behavior being tested. Avoid adding extra
preflight gates or separate validation steps. When unrelated diagnostics
help investigate a failure, report them without blocking the test.
