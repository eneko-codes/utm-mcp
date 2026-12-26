# utm-mcp

A local MCP server, written in Swift, that lets a model control the UTM virtual machines you allow on this Mac, and run shell commands inside them, without a shell on the Mac and without any network path to the VMs. It ships as a Claude extension.

It drives UTM with Apple events built in the server's own process, with the names and codes of UTM's scripting dictionary (`sdef /Applications/UTM.app`). Commands reach a guest through the QEMU guest agent, which talks to UTM over a virtual serial line, so they work in a VM that no network connects to this Mac. UTM must be running: this server never launches it.

Not affiliated with or endorsed by UTM or Turing Software.

## Tools

| Tool | What it does |
|---|---|
| `utm_status` | Whether UTM is installed and running, whether macOS lets this server control it, and the status of each allowed VM. It never launches UTM and never raises a permission dialog: it asks UTM about its machines only when macOS has already allowed it. |
| `utm_start_vm` | Starts or resumes a VM in the running UTM, and reads the state it caused for up to 3 seconds before saying it did not settle. |
| `utm_stop_vm` | Asks a VM's guest to shut down, as its power button would. Never forces it off. |
| `utm_get_ip_addresses` | The guest's IP addresses. |
| `utm_run_command` | Runs one shell command in a running QEMU VM, as an unprivileged guest account. Requires `expected_name`, the name the VM has now, and `confirm=true`. The command's text and output are never logged. |
| `utm_get_command_result` | The state and output of a command, in windows. |
| `utm_list_snapshots` | A VM's snapshots, oldest first, with their dates as ISO 8601 with this Mac's offset. |
| `utm_create_snapshot` | Saves a VM's current state. |
| `utm_restore_snapshot` | Goes back to a snapshot, discarding what came after. Requires `expected_name` and `confirm=true`. |

Each tool is its own permission switch in Claude. A VM is named by its name as `utm_status` lists it. `utm_status`, `utm_start_vm`, `utm_stop_vm` and `utm_get_ip_addresses` show the VM's id beside its name, and each snapshot is shown with its id. A name that is not the VM's present name is refused with both names before anything is sent. A call that has not finished after 190 seconds is abandoned, and a change it asked for may still happen.

There is deliberately no tool to delete a VM or a snapshot, change a VM's settings, copy files, send keystrokes, attach USB devices or force a VM off. UTM's scripting interface has all of those; this server never sends them.

## What keeps it contained

- **An allow-list of VMs.** Only the VMs named in the settings exist for the server. Any other VM is never listed and cannot be named, so a router VM kept off the list stays invisible.
- **An unprivileged account in the guest.** The guest agent runs as root, so the server never hands it the model's command directly. It runs `runuser -u <account> -- timeout … /bin/bash -lc <command>`, each word as its own argument, so the command reaches bash as that account and nothing is quoted twice.
- **A narrow guest agent.** Configure the guest agent to answer only the calls this server needs (below). That way its file and password calls stay off, even for UTM itself.
- **No script text.** Every value travels as a typed Apple event parameter, so a command is never placed in script source, and it never shows up in `ps`.
- **A narrow access group.** The sandbox lets this server send UTM only the commands in the access group `com.utmapp.UTM.vm-access` of UTM's dictionary. `delete` and `duplicate` are outside it, since the dictionary puts them in the wildcard group.

Whoever can control UTM on this Mac can still reach the guest agent as root. The account and the agent's allow-list limit what the model can do through this server, not what other software on the Mac can do.

## What it can reach

It runs inside the App Sandbox with the entitlements in `Resources/entitlements.plist`: `com.apple.security.scripting-targets` for UTM with the access group `com.utmapp.UTM.vm-access`, and write access to its own log folder. It cannot open your files, use the network or script another application. A command it runs inside a virtual machine is not limited by this sandbox.

The first call that needs UTM makes macOS ask whether `utm-mcp` may control UTM; the answer is kept under System Settings → Privacy & Security → Automation. `utm_status` reports the state without sending UTM an event and without asking.

## Log

Every call is logged, reads included, to `~/Library/Logs/codes.eneko.mcp/utm-mcp-<date>.jsonl`, one JSON object a line, readable by your account only and kept for 90 days. A line holds the time, the tool, its effect, the kind of object, the name and id of each VM and snapshot touched (a name is cut to 60 characters), how many there were, the outcome, the kind of error and the duration. A call that runs a command or restores a snapshot is written once before it acts and once after. It never holds a command, its output or any other argument.

## Setting up a guest

In a Debian guest, as root:

```bash
apt install qemu-guest-agent
```

```bash
adduser --disabled-password --gecos "" agent
```

The guest agent's configuration file `/etc/qemu/qemu-ga.conf` restricts the calls the agent answers. UTM's guest-agent client (QEMUKit's `QEMUGuestAgent.m`) only ever calls these:

- the `guest-sync-delimited` handshake;
- `guest-set-time`, which UTM uses to correct the clock after a resume;
- `guest-network-get-interfaces`, `guest-exec` and `guest-exec-status`, which this server uses;
- the `guest-file-*` calls, which this server doesn't use and which stay off here.

```ini
[general]
allow-rpcs=guest-sync-delimited,guest-set-time,guest-network-get-interfaces,guest-exec,guest-exec-status
```

Then restart the agent:

```bash
systemctl restart qemu-guest-agent
```

Leave `agent` out of `sudo`. UTM adds the guest agent's serial port to every QEMU VM on its own.

## Install and build

Requirements: macOS 27.0 or later on Apple silicon, Swift 6.0 or later (Xcode 27 ships it), UTM 5 and a code signing identity.

Run `./scripts/pack.sh` from the repository folder. It checks that neither Scripting Bridge nor AppleScript is used, builds the release binary for Apple silicon, takes the icon from the UTM.app installed on this Mac (the icon is never committed), signs the binary with the entitlements, checks the sandbox and the tools, and writes `dist/utm-mcp.mcpb`. Set `MCPB_SIGN_IDENTITY` to the name or hash of your Developer ID Application certificate; unset, it signs ad hoc and macOS asks for permission again after every rebuild. Then open `dist/utm-mcp.mcpb` with Claude Desktop and fill in the VMs and the account.

Open UTM first, then call `utm_status` and any tool that needs UTM, and approve the permission dialog. If UTM is closed and the tool `workspace_open_application` is available, Claude can open it with bundle identifier `com.utmapp.UTM`.

```bash
swift build --build-tests
swift test
```

The tests run against an in-memory fake of UTM's replies and need no permission and no running UTM. The tests that compare the server's codes with the installed dictionary are skipped where UTM is not installed.

## Known limits

- **Not run against UTM.** No Apple event has been sent to a real UTM by this version. What was checked without sending one: every class, command, parameter, property, enumerator and element code the server uses against the dictionary of UTM 5.0.9 installed on the build machine, that each command and class sits in the access group `com.utmapp.UTM.vm-access` and none needs the wildcard, and the descriptors of each event round-tripped. The shapes of UTM's replies (a specifier from `execute`, a record from `get result` with its fields under their codes or as user fields, an enumerator for a status) are taken from the dictionary and decoded in both forms the dictionary allows.
- **Not proven: that macOS lets `get` of properties and each command through with only the access group.** The standard `get` event is not in UTM's dictionary, so no test can show that macOS lets it pass under `com.apple.security.scripting-targets`. If a tool fails with a permission error after install although Automation is allowed, replace that entry in `Resources/entitlements.plist` with `com.apple.security.temporary-exception.apple-events` listing `com.utmapp.UTM`, add `com.apple.security.automation.apple-events`, and repack.
- **UTM is never launched.** A tool that needs UTM says so when it is not running and names the tool that opens it.
- **A command continues after the tool gives up.** It stops after its own `timeout_seconds`, up to 3600 seconds (exit code 124, or 137 if it ignores the first stop; the result says so), and nothing here can cancel it; a process it detaches can outlive that.
- **No audit of commands beyond the log.** The log names the VM and holds no command, so what was run is only in the conversation.
- **The guest account is the boundary.** `run_as` is a boundary only if that account has no sudo and the guest agent runs as root, which this server cannot check.
- **A VM can share a folder or a bridged network with this Mac.** Code run in the guest reaches whatever the VM has, and this server does not read a VM's configuration to warn about it.
- **State is read until it settles.** After a start or a stop request UTM may still show the old state; the result says so and claims no state it did not read.
- **Names are matched exactly.** A VM whose name differs in capitals or spaces from the setting is a different VM, and two VMs with one allowed name are refused as ambiguous.

## License

MIT.
