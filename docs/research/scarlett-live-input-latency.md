# Scarlett 2i2 input latency during live following

The roughly 100 ms groups in the November 29 rehearsal match the lower limit of Apple's audio tap. Virtual Conductor requested 256 frames, about 5.3 ms at the Scarlett's 48 kHz sample rate. Apple documents a supported buffer duration of 100–400 ms for that tap. A smaller request therefore gives the follower no assurance of earlier delivery. [Apple audio tap documentation](https://developer.apple.com/documentation/avfaudio/avaudionode/installaudiotap%28onbus%3Abuffersize%3Aformat%3Atapprovider%3A%29)

Focusrite explains that a Mac audio host controls the I/O buffer size and that its duration depends on the frame count and sample rate. Apple provides an audio sink for applications that need input on the real-time audio thread. Virtual Conductor uses the sink for live following so the recognizer can start working on each new block sooner. [Focusrite latency guide](https://support.focusrite.com/hc/en-gb/articles/207546885-What-is-latency-in-audio) · [Apple on real-time input with an audio sink](https://developer.apple.com/videos/play/wwdc2019/510/?time=235)

On the same Scarlett 2i2, Core Audio reported a 512-frame device buffer at 48 kHz in both tests. A one-second count after startup showed where the additional buffering occurred.

| Live input path | Frames per callback | Audio duration per callback | Callbacks in one second |
| --- | ---: | ---: | ---: |
| Audio tap with a 256-frame request | 4,800 | 100 ms | 10 |
| Audio sink | 512 | 10.7 ms | 94 |

A separate hardware test polled the app's input queue and compared the host clock with the timestamp of the oldest sample in each delivery. Its median age fell from 114 ms with the tap to 14–15 ms with the sink. The follower now receives audio at the device's cadence. The gain for a particular attack depends on where it falls within a block. Measuring the audible delay at measure 14 would also require timing the horn attack and the orchestral sound at the output. [Hardware measurement](../../Tests/ConductorCoreTests/DeviceBindingTests.swift)
