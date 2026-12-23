# Link705 Type A enclosure: Digirig Zero and GPS

A case to print for a Link705 card made of a Raspberry Pi Zero 2 W, a
[Digirig Zero hat](../../README.md#digirig-zero-hat) soldered to it, and an
Adafruit Mini GPS PA1010D on top of the hat. Closed, it is about
71 × 37.5 × 35 mm, small enough to fix to the side of a radio.

For a radio with audio, CAT and GPS on one USB cable, such as the QMX+, see
the other build: [Type B (USB), Zero2Go Omini](../Zero2Go%20Omini%20%28QMX+%29/README.md).

<p align="center">
  <a href="link705-enclosure-with-gps.png"><img src="link705-enclosure-with-gps.png" width="420" alt="A drawing of the two printed parts: the shell, with a round dome on its top, four screw holes in its corners, four round holes and one slot in its long side, and two openings in its end; and below it the cap, a flat plate with a rim, two crossed ribs and four screw holes"></a>
  <a href="../../docs/screenshots/enclosure/tx500mp-with-enclosure.jpg"><img src="../../docs/screenshots/enclosure/tx500mp-with-enclosure.jpg" width="190" alt="The printed enclosure on the right side of a Lab599 TX-500MP, the dome facing out"></a>
</p>

## Bill of materials

For Link705 Type A, one of each unless it says otherwise:

| Part | What it is for |
|---|---|
| [Raspberry Pi Zero 2 W](https://www.adafruit.com/product/5291) | The card |
| 40-pin header (2 × 20): the one in the hat's box | Joins the Pi and the hat |
| microSD card, any brand, 32 GB (the smallest commonly sold today) or larger | Holds the Link705 image |
| [Digirig Zero hat](https://digirig.net/product/digirig-zero/), which comes with a 40-pin header, standoffs, screws and nuts | Sound card and serial ports for the radio, and the card's power from 13.8 V |
| Digirig data cables for your radio. For the TX-500MP: the [Lab599 TX-500 cable set](https://digirig.net/product/tx-500-cables/), model **TX-500MP** | From the hat's jacks to the radio: CAT, audio and PTT |
| [5.5 × 2.1 mm barrel plug, angled, with a cable](https://a.co/d/0fIJDuyE) | Power for the card. For the TX-500MP it is soldered into the radio cable: see [Power from the TX-500MP](#power-from-the-tx-500mp) |
| [Adafruit Mini GPS PA1010D](https://www.adafruit.com/product/4415) | Position and time |
| [Grove to STEMMA QT cable](https://www.adafruit.com/product/4528), 100 mm, cut to length | From the GPS board to the hat's header. More flexible than the usual cable with a STEMMA QT plug at both ends, so it fits the tight space under the GPS board |
| M2.5 × 6 mm standoffs, **four**, from a standard standoff kit | Between the Pi and the hat |
| M2.5 standoffs, longer, **four**: the ones in the hat's box | On top of the hat |
| M2.5 × 6 mm screws with countersunk heads, **eight** | Close the case, four from each side |
| Kapton tape | Insulates the back of the GPS board and holds it on the hat |
| Hook-and-loop tape | Fixes the case to the radio |

The two printed parts are below.

## The two parts

GitHub shows an STL file in 3D: click one to turn it around.

| File | Part | Size |
|---|---|---|
| [`link705-enclosure-gps-top.stl`](link705-enclosure-gps-top.stl) | The shell, with the dome for the GPS antenna | 71 × 37.5 × 33.5 mm |
| [`link705-enclosure-cap.stl`](link705-enclosure-cap.stl) | The cap that closes the shell under the Pi | 71 × 36.5 × 3.5 mm |

Both files are in millimetres.

**The shell.** Walls 1.5 mm, top 2 mm, 24.5 mm high inside. A dome 25 mm
across and 7 mm high stands on the top, over the GPS board's antenna. What it
leaves open, and what it covers:

| Where | Opening | For |
|---|---|---|
| Long side | Four round holes, 5.3 mm | The hat's four 3.5 mm jacks: serial, and audio and PTT, for Radio A and Radio B |
| Long side | One slot, 10 × 5 mm | The Pi's USB port (the one for a radio or another USB device) |
| Long side | Two raised covers, no opening | The Pi's mini HDMI socket and its own power socket: neither is used |
| End | A hole, 8.6 × 11 mm | The hat's 13.8 V power socket, which powers the card |
| End | A slot, 14 × 5 mm | The Pi's SD card |
| Top | Four holes, 4.5 mm, countersunk | Screws, at the Pi's four mounting holes |

**The cap.** A 1.5 mm plate with a rim 2 mm high that goes inside the shell.
The rim is drawn at the size of the shell's opening (68 × 33.5 mm) with no
play, so it may want a light sanding. The Pi (65 × 30 mm) lies inside the
rim, over two crossed ribs. Four holes, 4.5 mm, countersunk from below, at
the Pi's mounting holes.

## Putting it together

<table>
  <tr valign="top">
    <td align="center" width="50%"><a href="../../docs/screenshots/enclosure/hat-soldered-to-pi.jpg"><img src="../../docs/screenshots/enclosure/hat-soldered-to-pi.jpg" width="400" alt="A Digirig Zero soldered to the header pins of a Raspberry Pi Zero 2 W, seen from the header's side, with brass standoffs between the two boards and on top of the hat"></a><br><sub>1. The hat soldered to the Pi's header, on standoffs</sub></td>
    <td align="center" width="50%"><a href="../../docs/screenshots/enclosure/gps-cable-soldered.jpg"><img src="../../docs/screenshots/enclosure/gps-cable-soldered.jpg" width="330" alt="A Digirig Zero from above with the four wires of a STEMMA QT cable soldered to its header: red to pin 17, black to pin 30, blue to pin 29 and yellow to pin 31; the cable's plug lies free"></a><br><sub>2. The GPS cable's four wires on the hat's header</sub></td>
  </tr>
  <tr valign="top">
    <td align="center"><a href="../../docs/screenshots/enclosure/gps-kapton-tape.jpg"><img src="../../docs/screenshots/enclosure/gps-kapton-tape.jpg" width="330" alt="The back of the Adafruit Mini GPS PA1010D board, covered with yellow Kapton tape"></a><br><sub>3. Kapton tape over the back of the GPS board</sub></td>
    <td align="center"><a href="../../docs/screenshots/enclosure/gps-on-hat-top.jpg"><img src="../../docs/screenshots/enclosure/gps-on-hat-top.jpg" width="400" alt="The GPS board lying on top of the hat, antenna up, held down with Kapton tape, the cable plugged into one of its two sockets; four brass standoffs stand at the corners"></a><br><sub>4. The GPS board on the hat, antenna up</sub></td>
  </tr>
  <tr valign="top">
    <td align="center" colspan="2"><a href="../../docs/screenshots/enclosure/gps-on-hat-front.jpg"><img src="../../docs/screenshots/enclosure/gps-on-hat-front.jpg" width="520" alt="The finished stack from the jack side: the Pi with its mini HDMI and two micro USB sockets below, the hat with its four jacks above it, the taped GPS board on top with the cable plugged in, and a standoff at each end"></a><br><sub>5. The stack that goes into the shell, from the jack side</sub></td>
  </tr>
</table>

1. **Solder the hat to the Pi**, with a standoff at each of the four mounting
   holes between the two boards (the 6 mm ones), and four more on top of the hat
   (the longer ones from the hat's box).
2. **Set the hat's DIP switches now.** The GPS board will lie over them.
   The settings for the TX-500MP are in the main README:
   [On the card](../../README.md#on-the-card).
3. **Cut the large Grove plug off the GPS cable,** with the wires at the length
   you need, **and solder them to the hat's header:** red to pin 17, black to
   pin 30, blue to pin 29, yellow to pin 31. The pins, and what never to
   connect, are in the main README:
   [Wiring a PA1010D](../../README.md#wiring-a-pa1010d).
4. **Cover the back of the GPS board with Kapton tape,** so that nothing on
   it can touch the hat.
5. **Lay the GPS board on the hat,** antenna up and in the middle, where the
   shell's dome is, and tape it down. Plug the cable into either of its two
   sockets.
6. **Flash the SD card and try the card before closing it:** the hat found
   (the Sound page shows it), the GPS found (the GPS tab shows it). The SD
   card can still be changed afterwards, through the slot in the shell's end.
7. **Close it:** the shell over the stack, the cap under the Pi, four
   M2.5 × 6 mm screws from each side into the standoffs.
8. **Fix it to the radio** with hook-and-loop tape on the cap.

## Power from the TX-500MP

Digirig's TX-500MP cable set carries CAT, audio and PTT, but no power for the
card. With a change to the cable, the radio's DATA port powers the card
too: an angled barrel plug is soldered into the cable's GX16 9-pin connector,
the one that goes to the DATA port.

The power comes from the radio's battery pack, so the pack must be fitted and
switched on.

<p align="center">
  <a href="../../docs/screenshots/enclosure/tx500mp-power-cable.jpg"><img src="../../docs/screenshots/enclosure/tx500mp-power-cable.jpg" width="560" alt="The modified TX-500MP cable. At one end an angled black barrel plug and two 3.5 mm plugs, one black and one green; at the other end two round threaded connectors. The barrel plug's cable runs along the other two, held by black heat-shrink tubing, into one of the round connectors, which is covered with heat-shrink tubing"></a>
  <br>
  <sub>The modified cable: the barrel plug's cable goes into the same round connector as the CAT cable</sub>
</p>

| Barrel plug | GX16 9-pin connector (DATA) |
|---|---|
| Centre, positive (+) | Pin 1, DC (9 to 15 V) |
| Shield, negative (−) | Pin 4, GND |

> [!CAUTION]
> **This is not for the faint of heart.** The pins are tiny and close
> together, and the cable is easily damaged. **If you are not sure you can do
> it, do not!** Ask Denis at [Digirig](https://digirig.net) to do it for you.
>
> A mistake here can also damage the radio or the card. Pin 1 carries the
> radio's supply voltage, and pin 3, two pins along, is a 3.3 V line. Change
> the 9-pin connector only: the 10-pin one (MIC/SP) has other signals on the
> same pin numbers. The pins are drawn in Lab599's TX-500MP manual, page 8.

<table>
  <tr valign="top">
    <td align="center" width="50%"><a href="../../docs/screenshots/enclosure/tx500mp-power-cable-soldering.jpg"><img src="../../docs/screenshots/enclosure/tx500mp-power-cable-soldering.jpg" width="330" alt="The inside of the GX16 connector held in a clamp, its metal shell off: the black insert with its row of thin pins, set in clear filling, and the red wire of the barrel plug's cable soldered to one of the pins"></a><br><sub>The shell off, and the red (positive) wire soldered to its pin</sub></td>
    <td align="center" width="50%"><a href="../../docs/screenshots/enclosure/tx500mp-power-cable-covered.jpg"><img src="../../docs/screenshots/enclosure/tx500mp-power-cable-covered.jpg" width="330" alt="The same connector held between two fingers, its pins now inside a white sleeve, with the two black cables coming out of it side by side"></a><br><sub>The pins covered by a white sleeve, with both cables coming out of it</sub></td>
  </tr>
</table>

1. **Unplug the cable** from the radio and from the card.
2. **Open the GX16 9-pin connector** and find pins 1 and 4. The pins are set
   in a filling: take away only as much as you need to reach those two.
3. **Slide heat-shrink tubing over the cables** before you solder.
4. **Solder the barrel plug's centre wire to pin 1 and its shield to pin 4.**
   Leave the wires that are already there as they are.
5. **Check with a meter before you plug anything in:** the plug's centre to
   pin 1, its shield to pin 4, and no connection between the two or to any
   pin beside them.
6. **Insulate the pins, close the connector** and shrink the tubing over it.
7. **Plug the cable into the radio only, and measure at the barrel plug:** 9
   to 15 V, centre positive. Then plug it into the hat's power socket.

## Good to know

- The card is powered through the hat's 13.8 V socket. The shell covers the
  Pi's own power socket.
- The shell is drawn for this stack. Another hat, or no GPS board, needs
  another shell. The cap is the same as in Type B.
- The GPS antenna looks out through the dome, so the dome should face away
  from the radio and, as far as it can, towards the sky.

The enclosure is part of Link705 and under the same [MIT License](../../LICENSE).
