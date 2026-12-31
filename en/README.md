# Accessible Apollo Mixer

Run a Universal Audio Apollo on the Mac with VoiceOver. Channels, plug-ins, 48V and the settings of the UAD Console all have names and values, and everything can be changed from the keyboard.

中文版：[zh-TW](../zh-TW/README.md)

## What it does

1. One strip per channel. The channel name tells you whether 48V is on, for example “Analog 1, 48V on”.
2. Faders, pan, preamp gain, sends, mute and solo.
3. Choose UAD plug-ins and adjust every knob. Only plug-ins you are authorized for are listed.
4. Save the settings of the whole mixer and load them later.
5. Console settings: monitor, headphones, cues, outputs, sample rate, clock and more.

## What you need

1. A Mac, a Universal Audio Apollo and its UAD software. Tested with UAD 12.1.1, an Apollo x8p Gen 2 and Apple silicon. Other models have not been tested.
2. The Apple Command Line Tools. If you do not have them, run `xcode-select --install` in Terminal.

## Installing

1. Download and unpack.
2. In Terminal, type `bash` and a space, paste `install.command` from the `en` folder, and press Return.
3. The program is called Apollo Mixer and goes to Applications in your home folder. No administrator password is needed.

## Using it

1. There are three pages at the top of the window: Tracks has the analog inputs and AUX, All has every channel, and Console has the other settings.
2. One step on a fader is 1 dB; with Shift and an arrow key it is 0.1 dB.
3. On a plug-in, open shows its knobs and list changes the plug-in. Channel EQ in that list is UAD Cambridge, which you need to be authorized for. It starts out flat.
4. Setup on each channel has the rest: input type, stereo, output and cue sends.
5. A stereo pair is called Analog 7/8.

## 48V

1. The switch is right below the name of each channel.
2. It always asks before switching on, and the default is Cancel. 48V can damage ribbon microphones, or equipment whose output is connected to the channel.
3. A stereo pair really has two, one on each side. If either is on, it says on. Switching always does both.
4. If it is changed somewhere else, you are told at once. If it cannot be read, it says unknown and never claims to be off.

## Mixer settings

1. Mixer settings at the top of the window saves, loads, replaces and deletes them.
2. Before loading, the current settings are saved as “Before last load”, so you can go back.
3. If the saved settings have 48V on, it names the channels and asks separately. If you say no, everything else is still loaded.
4. Monitor and headphone levels, sample rate and clock are not saved, so that loading never silences your screen reader or makes it suddenly loud.
5. These files are not UAD Console sessions, and neither program can open the other’s.

## Known limits

1. This is the first version, for the Mac only. Windows will follow later.
2. It uses the local interface of the UA Mixer Engine, which is not a public one. A UAD update may require changes here.
3. That interface is opened by the UAD software and has no password. Other computers on the same network can reach it, so use it only on networks you trust.
4. Muting the monitor or changing the sample rate or clock can silence your screen reader, so it asks first.

## Changing it

- `mixer.swift`: the mixer.
- `UAD.pm` and `mix`: saving and loading settings, also usable from Terminal.
- `tests/fake_engine.pl`: a fake engine, so that tests never touch the real Apollo.
- Send only `get`, `set`, `subscribe` and `unsubscribe`. Anything else crashes the UA Mixer Engine, and the plug-ins are gone when it restarts.

## Author

Paul Lo, [LinkedIn](https://www.linkedin.com/in/paul-lo-145538410). For problems with the program, please open an issue.

This is not a Universal Audio product and is not connected with the company. Apollo, UAD and Universal Audio are their trademarks.
