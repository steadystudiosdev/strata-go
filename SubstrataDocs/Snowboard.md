# Snowboard

The summoned snowboard rides as upstream's `SnowboardPhysics` (`SnowboardMotion`), with our own
tricks on top (`SnowboardTricks.swift`). The hoverboard shares the ride but keeps its own stance and
kickflip ([Hoverboard.md](Hoverboard.md)).

## Controls

- **Jump**: hold to crouch and charge, let go to jump, up to 1.6 times as fast.
- **360** and **Backflip**: in the air, or straight from the ground (they jump first). A 360 goes the
  way the stick steers, else clockwise. Both can run at once.
- **Grab**: hold in the air and the back hand takes the back of the board. It lets go by itself just
  before landing.

A trick is fitted to the time left before landing (`timeToLand`), and doesn't start if there is too
little. Snowboards fall at 70% of real gravity (`hangTime`) so there is time for one; upstream doesn't.
Riding off a ramp carries on up at the speed the ramp rose.

## The rider

`AvatarModel.snowboardPose`, after upstream's rider pose: feet in the script's `left_foot_point_os` and
`right_foot_point_os`, hips lower with speed, hard turns, a charging jump and a landing. The board
banks up to 35 degrees; the rider leans further from the ankles (60% of upstream's `rider_lean`, which
lays them almost flat) while the chest stays more upright. Others' riders are posed from the board's
velocity and turn rate. Strapped-on riders turn whichever way up the board does (`RiderStance`).

## Snow spray

`SnowboardMotion.spray` says what the board throws up and `SnowSpray` flies it. The edge spray while
carving or skidding is upstream's `emitCarveParticles`, brown where no snow lies. Ours adds powder off
the tail at speed, spray while braking and a puff on landing. At most 700 flakes (upstream 8,192, finer),
in one unlit mesh, only for the board we ride.

## Not done

Tracks in the snow (upstream `SnowTrackMap`), the sliding and landing sounds (upstream's carve loop is
derived from a non-commercial recording), and spray from other people's boards. Desktop shows our flips
and turns from the board's position and rotation; its rider holds no grab.
