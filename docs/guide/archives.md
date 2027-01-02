# Archives

## Extract

Drag archives, tap **⌘**, and drop on **EXTRACT**. It opens ZIP, 7z, RAR, TAR, GZ, BZ2, XZ, ZST, LZ4, ISO, CAB, LHA and
CPIO files.

- An archive with one folder inside gives you that folder. Otherwise everything goes into one new folder.
- Several archives give several results. If one fails, the others carry on.

## Convert

Use the **⇧** wheel to turn a ZIP, TAR or TAR.GZ into one of the others, or a RAR into any of them.

## What may be left out

The result tells you when something was left out, and why:

- items that try to write outside the folder;
- some links (see below);
- devices, and names the disk can't store;
- Mac metadata, such as tags and custom icons;
- files whose names can't be read;
- files that a RAR saves only as a pointer to another one;
- a second archive in the same file, when two were joined;
- files that only one of a disc image's two file lists has. Zivlet reads the ISO 9660 list, not UDF or HFS, so a disc that
  installs Windows may give you nothing but a README.

Links that lead to another item in the same folder stay links. Many Mac apps need theirs, so a zipped app comes out
whole, with its signature. A link is left out when it

- names a place on your Mac from the top, as `/Applications` does;
- leads out of the folder;
- leads to something that the archive doesn't have, or that was left out itself;
- spells a name in other capitals than the item has;
- goes through too many folders or other links, alone or together with the archive's other links;
- is encrypted;
- has one of a few rare characters in its name or its target, which a USB stick would take for another character;
- has a name that another item has too.

Apps and scripts stay programs. A disk that has no links gets none, and Zivlet tells you.

When two items have the same name, the second gets a number, and Zivlet tells you. In a TAR that was added to, the one with
the number is the newer version.

A lock, unlock or conversion makes an archive that replaces the old one. When a file's name can't be read, Zivlet makes
none, so that no file goes missing. Extract still saves the other files.

A RAR set needs all its parts. Drop them together. Zivlet can't read split ZIP, 7z, TAR and CAB archives.

A damaged archive is refused. Some RAR files hold files in a way that leaves Zivlet nothing to check them with. Zivlet
saves those and says how many it couldn't check. TAR, ISO and most CPIO files have no checksums at all, so nobody can tell
when a file in one has changed. ZST, LZ4, XZ, CAB and 7z files can be written without checksums too, and Zivlet doesn't tell
you when one was; only for LZ4 files in the old format does it say that it couldn't check them.

Some ZIP files use a compression method Zivlet can't read, such as Deflate64, which Windows may use for very large files.
Zivlet says so and extracts nothing.

A ZIP from an old program may not say how its names are written. Accents and letters of other alphabets can then come out
garbled. What is in the files is not affected.

Archive bombs, which unpack to a huge size, are stopped.

## Locked archives

A ZIP with a password asks for it first. Encrypted 7z and RAR files can't be opened.
