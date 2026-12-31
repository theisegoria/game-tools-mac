# Haptic Composer

Turns contacts, such as steps, hits and slides, into vibration and trigger feedback for a game controller. You describe materials and rules, not waveforms.

## Start

1. Open Footsteps in the sample project. To make your own, press ⌘K and search for "Make haptic rules".
2. In **Bench**, choose **Impact** or **Slide** and change the contact. The graphs follow.
3. In **Materials**, change how stiff, dense or damped a surface is.
4. In **Rules**, choose what happens for an event and a pair of materials.
5. Press ⌘S to save.

## The window

- **Materials:** the mechanical properties, with the resulting frequency and decay.
- **Rules:** the first rule that fits is used. Rules with a tag or a second material come before general ones.
- **Bench:** one contact, or the whole sequence when **Single contact** is off. **Edit Contacts…** in the **More** menu changes the sequence.
- **Mechanisms:** ten zones of resistance for a trigger.

## Export

- `haptic export` writes a complete Tactile library: patterns, drive clips and trigger feedback.
- `haptic render` writes one file: `s8` (signed 8-bit stereo at 3 kHz), `tactilepattern` or `tactiletrigger`.
- **Send to Game** sends the rules to a game on this Mac that listens for them.

## Limits

- Game Tools never plays to a controller, and the bench makes no sound. You see graphs only.
- The numbers are starting values. Nobody has checked them on hardware yet.
- Audio routes need an audio engine of your own.
