# Phone Racer (prototype)

Phones are tilt steering wheels for a racing game on your PC. Two Godot 4.7 projects:

- `Game` : runs on the PC. Racing on 3 closed-loop tracks (Meadow Loop, Canyon Hook,
  Snow Ring) with your Blender coupe (one colour per player), split screen with a chase
  camera behind each player's car, 3 laps, countdown, live positions, drift boosts,
  boost pads, original sound effects, and a QR code to download the phone app.
- `Controller` : the Android app. Hold the phone sideways like a wheel and tilt to steer.
  Right half of the screen = gas, left half = brake.


## Screenshots

![4-player split screen: drift, shield and minimap](docs/screenshots/01_4player_splitscreen_drift_shield_minimap.png)
![Start grid with traffic light and grandstands](docs/screenshots/03_start_grid_traffic_light_grandstands.png)
![Phone controller dashboard](docs/screenshots/08_phone_controller_dashboard.png)

More in [docs/screenshots](docs/screenshots).

## 1. Run the game on the PC
1. Godot 4.7 > Project Manager > Import > `PhoneRacer\Game\project.godot` > F5.
2. The first time, Windows asks to let Godot through the firewall: click **Allow** and tick
   **Private networks**. Without this, phones can't reach the game.
3. The top of the screen shows this PC's IP and the connected players.

## 2. Make the controller APK (one-time setup)
1. Godot > Editor > Editor Settings > Export > Android:
   - **Java SDK Path**: the JDK Android Studio installed, e.g. `C:\Program Files\Android\Android Studio\jbr`
     (or a folder in `C:\Users\<you>\.jdks`).
   - **Android SDK Path**: `C:\Users\<you>\AppData\Local\Android\Sdk`
   - Leave the debug keystore empty; Godot makes one.
2. Editor > Manage Export Templates > Download and Install (if not done already).
3. Import `PhoneRacer\Controller\project.godot`, then Project > Export > Android > Export Project.
   Untick "Export With Debug" only when you want a release build. The APK goes to `PhoneRacer\Build\`.
4. Friends get it by scanning the **QR code** on the game screen with their phone camera.
   That opens a page served by the game on your PC with a Download button (the game looks for
   `PhoneRacer\Build\PhoneRacerController.apk`). Android asks to allow installing apps from
   the browser once. Windows may ask again to let Godot through the firewall: click Allow.

Quick test without exporting: plug your phone in with USB debugging on, open the Controller
project and press the Android "Remote Debug" button (top right) to run it straight on the phone.

## 3. Play
On the PC: **ENTER** start race (or every phone holds GAS + BRAKE for 1.5 s), **T** change track
(in the lobby), **ESC** back to lobby, **F11** fullscreen. Arrow keys drive a test kart
(Up + Shift while turning = drift).

Racing:
- Tilt to steer, right half = gas, left half = brake.
- **Drift**: press BRAKE while turning at speed and keep it held. The **NITRO** meter fills in
  proportion to how far you drift (about 120 m of drifting fills it). Tap the round **NITRO**
  button (top right on the phone) to burn the whole meter for a speed burst.
  Every turn has a **drift zone** (blue dashed lines, about 18 m before and after the bend;
  zones close together are joined). Inside it the lightest tilt with BRAKE starts a drift.
  The drift angle follows your tilt in 5 steps per side. When you let go of BRAKE the car
  keeps its momentum and settles straight by itself, so only a small counter-tilt is needed.
- **Power-ups**: drive through the glowing **?** crates for a random one. Players further back
  get the stronger ones: Turbo Can (speed burst), Oil Slick (spins cars), Dart (fired at the
  car ahead), Shield (blocks the next hit), Shockwave (every car ahead wobbles).
- **Track pickups** lie on the road at 5 spots per track; you can see which one it is:
  Barrel (explodes and throws the car up), Banana (the car spins), Marbles (no grip, the car
  slides into the next corner) and Tire (rolled, the car it hits pulls to one side for 3 s).
- Everything you use goes **forward, at the car one place ahead of you**: thrown items land
  on the road just in front of that car. Leading with nobody ahead? It lands 45 m ahead of
  you, so watch out.
- Tap **ITEM** (top left on the phone) to use what you hold. You can hold one at a time.
  Keyboard test kart: N = nitro, I = item.
- Orange arrow pads on the road give a boost. Grass slows you down. Hitting the barriers or
  other karts slows you and buzzes your phone.
- The phone shows your lap and position, and buzzes on each lap and at the finish.
- **Garage** (opens after you connect, or press Garage): type your name and pick a car
  colour. Colours another player already has are greyed out.
- **Choose the track** in the lobby: click it in the list on the left of the PC screen,
  press T, or use the Track < > buttons in any phone's Garage screen.
- **Sens slider** 1 to 10: 1 = very calm (90 degrees of tilt for full lock), 10 = sharp
  (25 degrees). 5 is a good start. Straight ahead is always the phone held level (read from gravity),
  however it was tilted when you connected. The **Straight** button can switch to "mine"
  (your current angle = straight) and back to "level".
- Tracks: Meadow Loop (grass, river and lake), Canyon Hook (desert, river with bridges,
  mesas, cacti, palms) and Snow Ring (snow, frozen river, pines, snowmen). A start light
  counts down 3 reds, then green = GO.

- PC and phones on the same Wi-Fi (or the PC joined to a phone hotspot).
- Open the app: it finds the PC by itself and shows "Connected as P1" in your car's colour.
- If it stays on "Searching for PC...", type the PC IP shown on the game screen and press Connect.
  Clear the box and press Connect to go back to automatic.
- **Center**: hold the phone the way you like as "straight" and press it.
- **Invert**: press it if tilting right turns left.

## How the data flows
- Phone -> PC, broadcast: `FIND`. PC answers `HOST|pc name`.
- Phone -> PC, 60 times a second: `IN|player id|packet number|steer -1..1|gas|brake|name`
- Phone browser -> PC, TCP port 8080: the app download page (only used for installing).
- PC -> phone, 4 times a second: `ACK|slot|colour|status text` (lap and position)
- PC -> phone: `BUZZ|ms` vibrates the phone (bumps, laps, finish)
- All on UDP port 4242. Late packets are dropped using the packet number. A phone silent for
  3 seconds is removed.

Code: `Game/net_server.gd` (network), `Game/kart.gd` (driving, drift, boost),
`Game/track.gd` (builds a track from points), `Game/tracks.gd` (the track layouts: add your own
by listing points), `Game/main.gd` (race flow, camera, HUD), `Controller/main.gd` (whole app).
`Game/tests/autotest.gd` races two bots round every track headless to check laps work.
Sounds: see `Game/SOUNDS.md`.

The car is `Game/models/coupe.glb`, exported from `AR car game\assets\blend\coupe.blend`
(meshes only, no shadow plane). Its CarPaint material is recoloured per player in `kart.gd`.
To update it, re-export from Blender: File > Export > glTF 2.0 (.glb), Apply Modifiers on.
`Game/qr.gd` makes the QR code, `Game/app_server.gd` serves the download page.

## Make your own tracks
Open `TrackEditor.html` (double-click, it runs in Chrome or Edge, no internet needed).
- Start from a built-in track or the blank oval, or draw your own: Road tool, click to add
  points, drag to bend, right-click to delete. Green flag = start, arrow = race direction.
- Add boost pads (click on the road), grandstands (they face the road by themselves),
  rivers (bridges are built automatically), lakes, and trees, pines, bushes, rocks, cacti,
  palms, mesa rocks, snowmen and flowers. Shift + drag paints many objects.
- Pick the ground (grass, desert, snow), the road width and how much random scenery to add.
- **Save track** and put the .json file in `PhoneRacer\Game\custom_tracks\`. In the game
  lobby press **T** to cycle through tracks; new files are picked up without restarting.
- A red circle means the road crosses or touches itself; pull it apart or laps won't count.

## Getting the phone app from GitHub
The APK isn't stored in the repository (it's 57 MB). Either download it from the repo's
**Releases** page and put it in `PhoneRacer/Build/PhoneRacerController.apk`, or open the
`Controller` project in Godot 4.7 and use Project > Export > Android with that same path.
The game's QR code page serves the file from `Build/`.
