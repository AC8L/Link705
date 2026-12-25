# Link705 Type B (USB) enclosure: Zero2Go Omini, for the QMX+

A case to print for a Link705 card made of a Raspberry Pi Zero 2 W and a
[Zero2Go Omini](https://www.adafruit.com/product/4114) power supply, and
nothing else. It is for a radio like the QRP Labs QMX+, which has its own
sound card, CAT and GPS and gives the card all three over one USB cable: no
hat and no GPS board are needed.

Closed, it is about 71 × 36.5 × 20.5 mm, and the cable opening stands out
5 mm more.

For a radio wired by serial, audio and PTT cables, see the other build:
[Type A, Digirig Zero and GPS](../DigirigZero+GPS/README.md).

<p align="center">
  <a href="Link705%20Enclosure%20-%20Zero2Go.png"><img src="Link705%20Enclosure%20-%20Zero2Go.png" width="720" alt="A drawing of the three printed parts: a small round button; the shell, with a flat top, a round hole above a slot in its end, and in its long side a domed cable opening, a slot and three raised covers; and below it the cap, a flat plate with a rim, two crossed ribs and screw holes"></a>
  <br>
  <sub>The button, the shell and the cap</sub>
</p>

<table>
  <tr valign="top">
    <td align="center" width="50%"><a href="../../docs/screenshots/enclosure/qmx-in-hand.jpg"><img src="../../docs/screenshots/enclosure/qmx-in-hand.jpg" width="390" alt="A QRP Labs QMX+ held on the palm of a hand, its front panel towards the camera and its display lit green on 7.074.00. The black Link705 enclosure is fixed to the radio's left side, and a cable leaves it towards the back"></a><br><sub>A network (and iOS) enabled QMX+, ready for a field day</sub></td>
    <td align="center" width="50%"><a href="../../docs/screenshots/enclosure/qmx-with-enclosure.jpg"><img src="../../docs/screenshots/enclosure/qmx-with-enclosure.jpg" width="390" alt="A QRP Labs QMX+ seen from behind, with Link705 in its flat black 3D-printed enclosure fixed to the radio's side; the end of the enclosure that faces the camera has the slot for the SD card and the button. A braided USB cable runs from the radio's back panel to the card. A power splitter cable has one plug in the radio's DC socket and the other joined to the card's power lead, and its socket for the power supply lies free in front. The photo's background is cut away"></a><br><sub>From behind: one USB cable to the radio, and a splitter that powers both</sub></td>
  </tr>
</table>

## Bill of materials

For Link705 Type B (USB), one of each, except the screws and the tape:

| Part | What it is for |
|---|---|
| [Raspberry Pi Zero 2 W](https://www.adafruit.com/product/5291) | The card |
| 40-pin header (2 × 20), or a Pi sold with one soldered on | Joins the Pi and the Zero2Go |
| microSD card, any brand, 32 GB (the smallest commonly sold today) or larger | Holds the Link705 image |
| [Zero2Go Omini power supply (Rev2)](https://www.adafruit.com/product/4114) | Powers the Pi, on its header. Its plastic spacers are used too |
| [USB-C to micro USB cable, 1 ft](https://a.co/d/019FRq3V) | From the radio to the card: audio, CAT and GPS |
| [Micro USB to micro USB elbow adapter](https://a.co/d/00cwA9Oe) (sold as a pack of 3) | Turns that cable's plug at the Pi's USB port |
| [5.5 × 2.1 mm barrel power splitter cable](https://a.co/d/0gi3fKY4), one female to two male (sold as a pack of 3) | One power supply for both the radio and the card |
| [5.5 × 2.1 mm female pigtail cable](https://a.co/d/06KVTqXc), bare wires at the other end (sold as a pack of 5) | From the splitter to the Zero2Go's wire terminal |
| [M2.5-0.45 × 14 mm flat head socket cap screws](https://a.co/d/0eg2my2B), **four** (sold as a pack of 100) | Close the case, from below |
| Kapton tape | Insulates the underside of the Zero2Go over the Pi's HDMI socket |

The three printed parts are below.

## The three parts

GitHub shows an STL file in 3D: click one to turn it around.

| File | Part | Size |
|---|---|---|
| [`Link705 Enclosure - Zero2Go - Top.stl`](Link705%20Enclosure%20-%20Zero2Go%20-%20Top.stl) | The shell | 71 × 41.5 × 19 mm, cable opening included |
| [`Link705 Enclosure - Zero2Go - Button.stl`](Link705%20Enclosure%20-%20Zero2Go%20-%20Button.stl) | The button that reaches the Zero2Go's own | 5.8 mm across, 3 mm long |
| [`Link705 Enclosure - Cap.stl`](Link705%20Enclosure%20-%20Cap.stl) | The cap that closes the shell under the Pi, the same as in Type A | 71 × 36.5 × 3.5 mm |

All files are in millimetres.

**The shell.** Walls 1.5 mm, top 2 mm, 17 mm high inside. What it leaves
open, and what it covers:

| Where | Opening | For |
|---|---|---|
| Long side | A domed cable opening, 3.75 mm | The two power wires, to the Zero2Go's wire terminal (input C) |
| Long side | One slot, 10 × 5 mm | The Pi's USB port, for the radio |
| Long side | Three raised covers, no opening | The Pi's mini HDMI socket, the Pi's own power socket and the Zero2Go's USB-C socket (input A): none is used |
| End | A round hole, 4 mm | The button |
| End | A slot, 14 × 5 mm | The Pi's SD card |

Inside its top are four posts with 2.5 mm holes for the screws, at the Pi's
four mounting holes. No screw shows on the top.

**The button.** A 3.8 mm pin that goes out through the round hole, with a
5.8 mm collar that keeps it inside.

**The cap.** A 1.5 mm plate with a rim 2 mm high that goes inside the shell.
The rim is drawn at the size of the shell's opening (68 × 33.5 mm) with no
play, so it may want a light sanding. Four holes, countersunk from below, at
the Pi's mounting holes.

## Putting it together

<table>
  <tr valign="top">
    <td align="center" width="62%"><a href="../../docs/screenshots/enclosure/zero2go-on-pi.jpg"><img src="../../docs/screenshots/enclosure/zero2go-on-pi.jpg" width="460" alt="A Zero2Go Omini, Rev2, on a Raspberry Pi Zero 2 W, lifted out of the open shell and resting on its edge: the 40-pin header along the top, the Zero2Go's small button at its left end, a red and a black wire in its two-lever wire terminal, a white battery socket and a USB-C socket; a yellow layer shows between the two boards at their edges. Inside the shell are the four screw posts, and the slot and the round hole in its end"></a><br><sub>Steps 2 and 4: the Zero2Go on the Pi's header, parts up, with the two power wires in its wire terminal, before the shell goes over it</sub></td>
    <td align="center" width="38%"><a href="../../docs/screenshots/enclosure/zero2go-enclosure-cables.jpg"><img src="../../docs/screenshots/enclosure/zero2go-enclosure-cables.jpg" width="232" alt="The closed black enclosure from above, lying on a carpet. A thin power lead comes out of the domed cable opening in its long side and ends in a barrel socket. Below it, a black elbow adapter is plugged into the slot for the Pi's USB port, and a braided USB cable with a grey metal plug is plugged into the adapter"></a><br><sub>Steps 4 and 8: closed, with the pigtail in the cable opening and the USB cable on its elbow adapter</sub></td>
  </tr>
</table>

> [!WARNING]
> **Short circuit: insulate the Zero2Go before you fit it.** The metal top of
> the Pi's mini HDMI socket sits right under the Zero2Go's power contacts and
> can short them. Cover that part of the Zero2Go's underside with Kapton tape,
> and use the plastic spacers that come with the Zero2Go to keep the two
> boards a safe distance apart. Do both before you connect power.

1. **Cover the underside of the Zero2Go with Kapton tape** where it lies over
   the Pi's mini HDMI socket, so that no power contact is left bare there.
2. **Fit the Zero2Go to the Pi's 40-pin header,** right side up: its parts
   face away from the Pi. **Put the four plastic spacers that come with it
   between the boards,** one at each mounting hole, and check that nothing on
   the Zero2Go touches the HDMI socket. A Pi without a header needs one soldered on first.
   The pictures are in
   [the maker's manual](https://www.uugear.com/doc/Zero2Go_Omini_Rev2_UserManual.pdf),
   "Mounting Zero2Go on Raspberry Pi Zero".
3. **Flash the SD card and try the card before closing it.** The SD card can
   still be changed afterwards, through the slot in the shell's end.
4. **Put the pigtail's bare wires through the cable opening** from outside,
   then into the Zero2Go's wire terminal. **Check plus and minus** against the marks on
   the board before you connect power.
5. **Put the button in its hole** from inside, collar inwards.
6. **Close it:** the shell over the stack, the cap under the Pi, the four
   M2.5 × 14 mm screws from below into the shell's posts.
7. **Connect the power:** the supply into the splitter, one of its plugs into
   the radio and the other into the pigtail.
8. **Connect the radio** to the Pi's USB port with the USB cable, the elbow
   adapter at the Pi's end, and set up the QMX+ to stream
   its GPS: [The QMX+](../../README.md#the-qmx) in the main README.

## Good to know

- **Power:** 3.5 to 28 V DC, so a radio's 12 or 13.8 V supply will do. The
  maker advises against 5.5 to 7 V. The Zero2Go gives the Pi 5 V, up to 2 A.
- **Press the button to switch on.** As it is delivered, the Zero2Go waits
  for a press after power is connected, and its LED blinks red meanwhile.
- **Shut down from the card's Main page.** The Zero2Go's own software is not
  on the card, so do not count on the button for a clean shutdown. A long
  press cuts the power.
- The Zero2Go does not charge a battery.

The enclosure is part of Link705 and under the same [MIT License](../../LICENSE).
