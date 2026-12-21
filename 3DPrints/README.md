# Link705 enclosure

A case to print for a Link705 card made of a Raspberry Pi Zero 2 W, a
[Digirig Zero hat](../README.md#digirig-zero-hat) soldered to it, and an
Adafruit Mini GPS PA1010D on top of the hat. Closed, it is about
71 × 37.5 × 35 mm, small enough to fix to the side of a radio.

<p align="center">
  <a href="link705-enclosure-with-gps.png"><img src="link705-enclosure-with-gps.png" width="420" alt="A drawing of the two printed parts: the shell, with a round dome on its top, four screw holes in its corners, four round holes and one slot in its long side, and two openings in its end; and below it the cap, a flat plate with a rim, two crossed ribs and four screw holes"></a>
  <a href="../docs/screenshots/enclosure/tx500mp-with-enclosure.jpg"><img src="../docs/screenshots/enclosure/tx500mp-with-enclosure.jpg" width="190" alt="The printed enclosure on the right side of a Lab599 TX-500MP, the dome facing out"></a>
</p>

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
    <td align="center" width="50%"><a href="../docs/screenshots/enclosure/hat-soldered-to-pi.jpg"><img src="../docs/screenshots/enclosure/hat-soldered-to-pi.jpg" width="400" alt="A Digirig Zero soldered to the header pins of a Raspberry Pi Zero 2 W, seen from the header's side, with brass standoffs between the two boards and on top of the hat"></a><br><sub>1. The hat soldered to the Pi's header, on standoffs</sub></td>
    <td align="center" width="50%"><a href="../docs/screenshots/enclosure/gps-cable-soldered.jpg"><img src="../docs/screenshots/enclosure/gps-cable-soldered.jpg" width="330" alt="A Digirig Zero from above with the four wires of a STEMMA QT cable soldered to its header: red to pin 17, black to pin 30, blue to pin 29 and yellow to pin 31; the cable's plug lies free"></a><br><sub>2. The GPS cable's four wires on the hat's header</sub></td>
  </tr>
  <tr valign="top">
    <td align="center"><a href="../docs/screenshots/enclosure/gps-kapton-tape.jpg"><img src="../docs/screenshots/enclosure/gps-kapton-tape.jpg" width="330" alt="The back of the Adafruit Mini GPS PA1010D board, covered with yellow Kapton tape"></a><br><sub>3. Kapton tape over the back of the GPS board</sub></td>
    <td align="center"><a href="../docs/screenshots/enclosure/gps-on-hat-top.jpg"><img src="../docs/screenshots/enclosure/gps-on-hat-top.jpg" width="400" alt="The GPS board lying on top of the hat, antenna up, held down with Kapton tape, the cable plugged into one of its two sockets; four brass standoffs stand at the corners"></a><br><sub>4. The GPS board on the hat, antenna up</sub></td>
  </tr>
  <tr valign="top">
    <td align="center" colspan="2"><a href="../docs/screenshots/enclosure/gps-on-hat-front.jpg"><img src="../docs/screenshots/enclosure/gps-on-hat-front.jpg" width="520" alt="The finished stack from the jack side: the Pi with its mini HDMI and two micro USB sockets below, the hat with its four jacks above it, the taped GPS board on top with the cable plugged in, and a standoff at each end"></a><br><sub>5. The stack that goes into the shell, from the jack side</sub></td>
  </tr>
</table>

1. **Solder the hat to the Pi**, with a standoff at each of the four mounting
   holes between the two boards, and four more on top of the hat.
2. **Set the hat's DIP switches now.** The GPS board will lie over them.
3. **Solder the GPS cable to the hat's header:** red to pin 17, black to
   pin 30, blue to pin 29, yellow to pin 31. The pins, and what never to
   connect, are in the main README:
   [Wiring a PA1010D](../README.md#wiring-a-pa1010d).
4. **Cover the back of the GPS board with Kapton tape,** so that nothing on
   it can touch the hat.
5. **Lay the GPS board on the hat,** antenna up and in the middle, where the
   shell's dome is, and tape it down. Plug the cable into either of its two
   sockets.
6. **Flash the SD card and try the card before closing it:** the hat found
   (the Sound page shows it), the GPS found (the GPS tab shows it). The SD
   card can still be changed afterwards, through the slot in the shell's end.
7. **Close it:** the shell over the stack, the cap under the Pi, four screws
   from each side into the standoffs.
8. **Fix it to the radio** with hook-and-loop tape on the cap.

## Good to know

- The card is powered through the hat's 13.8 V socket. The shell covers the
  Pi's own power socket.
- The shell is drawn for this stack. Another hat, or no GPS board, needs
  another shell.
- The GPS antenna looks out through the dome, so the dome should face away
  from the radio and, as far as it can, towards the sky.

The enclosure is part of Link705 and under the same [MIT License](../LICENSE).
