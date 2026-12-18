# CLAUDE.md

## Data rule

Tests run against fakes: `FakeUTM` stands in for the controller, and `UTMEventFake` stands in for UTM's replies to Apple events. Nothing in a test sends an Apple event.

Never start, stop, snapshot, restore or run a command in the owner's VMs on your own, and never send UTM an Apple event. Checking against live UTM is the owner's call: ask once, as an explicit choice, saying exactly which calls you will make and on which VM. The gentlest are `utm_status` and `utm_list_snapshots`. A yes covers that run only.

## What this is

A local MCP server (Swift 6, stdio) that drives UTM with Apple events built in its own process, limited to an allow-list of VMs, with commands run through the QEMU guest agent. No network, no third-party dependency. The MCP protocol is `MCPServer.swift` over Foundation.

## How it reaches UTM

`AppleEvents.swift` and `AppleEventDescriptors.swift` build and decode events; `UTMDictionary.swift` holds every code the server uses; `EventUTMController.swift` is the controller behind the `UTMController` protocol; `SystemUTMConnection.swift` sends. A specifier has no range and no test, only an element, all of them, or one by id: the mistake cannot be written.

`sdef /Applications/UTM.app` is the authority on what an event may say. `SdefTests` compares every class, command, parameter, property, enumerator, element and access group in `UTMDictionary.swift` with the installed dictionary, and fails when a property of a class this server reads has no tool and is not named there as left out. They are skipped where UTM is not installed.

`scripts/check-no-scripting-bridge.sh` fails the packing, and `NoScriptingBridgeTests` the suite, when a source uses Scripting Bridge, `NSAppleScript` or `osascript`.

Every reply's error number is checked. A failed read is `UTMError.readFailed` naming the property and the number, and only the missing value `msng` is empty. A row whose value has an unexpected type is left out of a listing and counted, and the notice says so.

A property of an object a command returned is read with a second `get` on the specifier it returned: `execute` answers a guest process, `create snapshot` a snapshot. A property of many objects is one event (`every virtual machine`), never one per row.

A guest process answers `get result` once; the server keeps the result (`CommandResults`) and asks the guest first, because a restarted guest reuses pids. The reply is a record whose fields come under their codes; the same fields as user fields (`usrf`, name and value in turn) are read as well.

After a start or a stop request the machine is read again until its status is one the request can cause, for at most `ToolCatalog.settleSeconds`; then the result says it did not settle and claims no state.

## The sandbox

The entitlement is `com.apple.security.scripting-targets` with the access group `com.utmapp.UTM.vm-access`, which UTM's dictionary puts on every suite this server uses. `delete` and `duplicate` carry the wildcard group, so the sandbox keeps them out. The standard `get` event is not in the dictionary, so that macOS lets it pass under the group is not proven; the fallback is in the README.

UTM is never launched: `SystemUTMConnection.deliver` refuses with -600 when it is not running, and every tool checks first. `utm_status` asks UTM only when `AEDeterminePermissionToAutomateTarget` says it is already allowed, so it cannot raise the dialog.

## Names

A VM is addressed by its name in the settings and by the id UTM gives it. `expected_name` of `utm_run_command` and `utm_restore_snapshot` is compared with the name read from UTM for the machine found, before anything is sent. The command's text and output are never logged: the log takes only `expected_name` and the objects a reply names, and `ToolContractTests` holds it.

## Bounds

The constants are in `ToolCatalog`, and descriptions, schemas and instructions quote them by interpolation. `BoundsTests` holds the longest window and page under the longest result, errors under the longest error, every description and the instructions under their limit, and the call limit under the standard's 200 seconds.

## Changes

- Three files carry the version and must agree: `extension/manifest.json`, `UTMMCPServer.version` in `Server.swift` and `CFBundleShortVersionString` in `Resources/Info.plist`. `ReleaseTests` checks it.
- The text the model reads is code: the instructions, the tool and argument descriptions and the manifest change in the same commit as the behaviour.
