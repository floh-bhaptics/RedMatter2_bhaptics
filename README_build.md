# RedMatter2_bhaptics: events and building

Information for developers. To install the mod, see [README.md](README.md).

## Events in the developer portal

Intensity is 1.0 and there is no direction unless noted. `_l/r` means two events, one for each real hand (left-handed players have the gun on the left). Names are lower case in the portal.

| Event | Plays when | Suggested length | Intensity, direction |
|---|---|---|---|
| `heartbeat` | Mod connected; every second below 35 % health; heartbeats in the story | under 1000 ms | |
| `impact` | Player loses health | 200 - 400 ms | 0.4 - 1.0 by damage, angle of the projectile if known |
| `death` | Player dies | any | |
| `recoil_l/r` | Gun fired | 100 - 150 ms | |
| `gunoverheat_l/r` | The gun is too hot to fire | 300 - 500 ms | |
| `toolswitch_l/r` | Another tool or the claws on that hand | 200 - 300 ms | |
| `scan_l/r` | **Repeats** while the scanner reads something | 500 ms | |
| `flareshoot_l/r` | Light pill shot | 200 ms | |
| `forcelock_l/r` | The claws found something to pull | 100 - 150 ms | |
| `hackpull_l/r` | Hacking plug pulled out | 200 ms | |
| `hackconnect_l/r` | Hacking plug connected to a terminal | 200 ms | |
| `hacking_l/r` | Once after connecting, stopped if the plug is pulled | any, 2000 - 4000 ms fit well | |
| `hackretract_l/r` | Cable pulls the plug back | 300 - 500 ms | |
| `controllerhaptic_l/r` | A notification on the screen, or the hand does something that makes a sound (grabbing, buttons, levers, plugs, bumping into things) | 50 - 100 ms | 0.1 - 1.0 |
| `jetstart` | Jump or start of the jetpack | 200 - 300 ms | |
| `jetboost` | **Repeats** while the jetpack boosts | 1000 ms | |
| `jetbrake` | **Repeats** while braking or gliding, weaker than the boost | 1000 ms | |
| `land` | Landing | 200 - 300 ms | 0.4 - 1.0 by speed |
| `explosion` | Explosion or enemy blowing up within 25 m, crash in the intro | 500 ms | 1.0 - 0.3 by distance, half of that for droids, angle |
| `hallucination` | Jumping into or out of a hallucination | 1000 - 2000 ms | |
| `rumble` | The building shakes near the end | 1000 - 2000 ms | |
| `glitch` | **Repeats** while the picture glitches | 300 - 500 ms | |
| `apparition` | The shadow cosmonaut appears (inside the ball) or moves | any | |
| `oneiricdoor` | A door opens inside a hallucination | any | |
| `bubbles` | Little bubbles slowly form the ball, about 15 s before the cosmonaut | 2000 ms or more | |
| `visiongun` | The gun forms in the vision in the vault | any | |
| `teleport` | Teleporter in the quantum lab | any | |
| `portal` | Last step of the story, into the white | 2000 ms or more | |

Repeating patterns start again when they are over and are stopped at the end, so they can have any length. They should begin and end with about the same strength. Directional patterns (`impact`, `explosion`) should be drawn on the **front** of the vest; the mod rotates them.

## How it works

The mod has no hooks. Nearly everything in this game is C++ code that calls itself directly, so hooks would not notice it. The mod reads the game's objects about 40 to 60 times per second instead.

- **Sounds:** the game creates an `AudioComponent` for most of its sounds. The mod looks for new ones in the world settings, the player and both controllers. The name of the sound says what happened (`Jetpack_loop`, `reading_ray_loop`, `oniric_teleport`, ...). The hand is the controller that owns the sound, or the one within 45 cm of it.
- **Tools:** `ScreenOn`, `LanternOn` and `TweezersOn` of the controller animation for the scanner hand. For the gun hand, `Retracted` of the gun animation. Don't use the visibility of the claws, they flicker while shooting.
- **Shots:** `Recoiling` of the gun animation, the sound, or a `GunProjectileBP_C` that starts to move close to the gun, whichever comes first.
- **Grabbing:** `GrabbedComponent` of the physics handles of both controllers.
- **Lock-on:** the light `ForceHighlight` of the controllers. There is no effect for pulling, because nothing was found that tells when it happens; the beam `ForcePowerMesh` is there as soon as the claws are locked on.
- **Rumble:** the list of active force feedback effects in the player controller. It has no information about the hand, and most rumble of the game isn't in it.
- **Hacking:** `GetConnectedLinkage()` of the plug tells if it is connected to a `HackPortLinkageCmp`, and its distance to `HackingToolSocket` if it was pulled out. Pulling it out is noticed by the sound `conector_out`, which comes earlier. Nothing was found that tells how long the hacking takes.
- **Building shaking:** the sounds `Explosion_end_1` to `3`.
- **Health:** only `MaxLife` has a name. The current health is searched among the unnamed values of the same object: the one that starts at the maximum and drops when hit. The log says where it was found.
- **Direction of hits:** the last enemy projectile within 3 m of the head.
- **Light pills:** a new `FlareBP_C` in the level's list of actors.

### memory_reader.dll

Sounds, rumble, health and the list of actors have no names that UE4SS can use, so they are read directly from memory. `lib\memory_reader.dll` (source: `native\memory_reader.c`) has a single function that reads bytes, never writes, and returns nil instead of crashing for a wrong address. The offsets are at "Memory layout" in `main.lua`. The unnamed ones follow from the gaps in the header dump and are checked at runtime. It includes [Lua 5.4](https://www.lua.org/) (MIT license), built from the copy in UE4SS 3.0.1.

`lib\game_thread.dll` is the same as in AsgardsWrath_bhaptics, see `native\game_thread.c`.

## Building

Open `RedMatter2_bhaptics.sln` in Visual Studio and build the `Deploy|x64` configuration. This runs `build\deploy.ps1`, which
- copies `scripts\main.lua` and the DLLs into the game's `Mods\RedMatter2_bhaptics\Scripts\` folder (path set in `GameWin64` in the `.vcxproj`)
- runs `ue4ss\configure_ue4ss.ps1`, which turns off the hooks and sample mods of UE4SS and keeps the original files as `*.bak`
- adds the mod to `mods.txt` if needed
- creates `release\RedMatter2_bhaptics.zip`

The DLLs in `lib` are ready to use and are not built by this.

## Debugging

Names read from memory need care: UE4SS adds `_0` to a name that is made from its index, and Unreal keeps the number of names like `Pistol_shot_3` separately. `NameText()` takes care of both.

With `DEBUG = true`, effects, sounds, new actors, rumble effects and changed states are written to `Win64\UE4SS.log`. Set it to `false` for a release, and keep `MOD_VERSION` in line with the release tag. Events that were sent but didn't play are always reported in the log, once for each event.

## Credits

- Built with [UE4SS](https://github.com/UE4SS-RE/RE-UE4SS) and the [bHaptics SDK](https://www.bhaptics.com/develop)
