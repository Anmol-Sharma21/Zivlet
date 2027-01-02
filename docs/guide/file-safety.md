# How Zivlet opens files safely

A PDF, a picture, an archive or an Office file can be built to attack the program that opens it. Zivlet opens them in a
separate process, the worker, which macOS keeps in a sandbox.

## What happens when you convert a file

1. The app, or the `zivlet` command, makes a hidden folder next to where the result will go.
2. It gives the worker permission to read your file, and to write in that hidden folder.
3. The worker reads the file and writes the result into the hidden folder.
4. The app copies the result into a second hidden folder, which the worker never gets, and checks the copy: ordinary
   files, named as they should be, with nothing attached to them. Then it moves the copy into place and removes both
   folders. On most Mac disks the copy takes no extra time or space. On exFAT, FAT and some network drives it is a real
   copy, which needs room for the result twice for a moment.

The worker can't change your original, open your other files, connect to the network itself or start other programs. One
that was taken over could still ask another app, such as your browser, to open a web address, which can send data out.

If the worker can't be given your file, or is not in its sandbox, the job fails. Zivlet never opens the file without the
sandbox instead.

Video and audio go to ffmpeg, which has a sandbox of its own.

## What the sandbox does not stop

A sandbox limits damage; it does not make a hostile file harmless. [SECURITY.md](../../SECURITY.md#the-workers-sandbox)
lists what a worker that was taken over could still reach. Four things matter most:

- it can spoil the contents of a result;
- it may be able to read a file you converted again later, though not change it;
- if the file is on an open disk image (DMG), it may be able to read everything in that image;
- it can send data out by making another app open a web address.

Files you extract from an archive keep what the archive says about them, so a program in it stays a program. If the
archive came from the internet, everything from it is marked as such, and macOS asks before it opens an app from it.

## The files macOS keeps for it

macOS gives every sandboxed program a folder of its own. Zivlet's two are
`~/Library/Containers/app.zivlet.Zivlet.Worker` and `~/Library/Containers/app.zivlet.Zivlet.Grants`. They hold settings
and temporary files. Zivlet keeps none of your documents there, but a worker that was taken over could.
