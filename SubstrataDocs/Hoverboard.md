# Hoverboard

The hoverboard is Strata Go's own vehicle: an original model (`Tools/Hoverboard/make_hoverboard.py`
writes `Packages/SubstrataKit/Sources/SubstrataWorld/Vehicles/hoverboard.bmesh` and prints its
resource URL), ridden like the snowboard but floating about 15 cm above the ground (the board's
origin 0.2 m up), with a gentle bob, a cyan glow under it and over water rather than through it.

The deck carries the Strata Go logo landscape along its length: the white visor on the left,
then STRATA GO across the rest, reading for the rider looking down. The rider stands side on in a crouch with both feet on the deck's
middle line, kicks the ground with the back foot while pushing, and pulls the feet up through a
kickflip. Holding Jump sinks the rider lower and charges a jump up to 1.6 times as fast;
Kickflip also works in the air (`BoardStance`, two-bone leg inverse kinematics in `AvatarModel.boardPose`).

Controls: the stick pushes either way along the board (back brakes, then rides backwards),
steering turns it even when stopped, Jump and Kickflip buttons replace the big Get Off button
(Get Off moves to its left). Brushing a wall slides along it instead of stopping dead.

## How it works with an unmodified server

Servers let anyone summon only upstream's six vehicle models (`userCanCreateSummonedObject` in
`server/ObjectPermissions.cpp`). So the hoverboard is created on the server **as a snowboard**:
the snowboard's model URL, with the hoverboard's script (`summoned_hoverboard_script.xml`, a
`<snowboard>` with our extra `<hover_height>`) and its four materials.

- This app sees a summoned snowboard whose script hovers and draws it with the bundled
  hoverboard model (`SummonedVehicle.drawnLocally`, applied as objects arrive in `WorldState`).
  The file is served from the app (`ResourceLoader.provide`), never downloaded.
- Desktop and web clients draw a dark snowboard (the hoverboard's first material) floating at
  the height we send. They ignore `<hover_height>`; if one of them drives it, it rides as a
  plain snowboard.

## What a server needs so everyone sees the real model

In a fork of the server:

1. Accept the hoverboard's model URL for summoned objects in `userCanCreateSummonedObject`
   (`hoverboard_bmesh_<hash>.bmesh`, as `SummonedVehicle.hoverboardModelURL`).
2. Have the server hold the file: it asks for it with `GetFile` when an object names a model it
   doesn't have, and the app uploads files it has offered (`WorldSession.offerFiles`).

Then `SummonedVehicle.hoverboard.modelURL` can name the hoverboard model directly, offering the
file on summon, and `drawnLocally` stays for boards made before.
