# Copy to and Move to

Drag files, tap **⌃ Control**, drop them on **COPY** or **MOVE**, and choose a folder. In the Finder menu and the Drop
Box they are called **Copy to…** and **Move to…**. Nothing is overwritten: if the folder already has an item with that name, yours gets a number.

## Moving to another drive

On the same drive a move is immediate. To another drive, such as a USB stick, Zivlet

1. copies the item and compares the copy with the original;
2. waits until the drive has saved it;
3. puts your original in the Trash. It is never deleted outright.

If something goes wrong on the way, or you change the file in the meantime, your original stays where it is and Zivlet
tells you why.

## Undo

You can undo for 24 hours. A copy or a moved item that you have changed since is not thrown away: Zivlet keeps it and
says so.

## What can't be moved or copied

- **Locked items** can't be moved to another drive. Unlock them first in the Finder's **Get Info** window.
- **Some old Mac files** have a second part, a resource fork, which USB sticks formatted as exFAT or FAT can't store.
  Zivlet names the file and copies nothing, rather than lose that part.

## Names on USB sticks

On exFAT and FAT drives, macOS itself has trouble with a few names, such as some in Hindi. Zivlet can write and remove
them, but other programs, and the `rm` command, may not find them. Windows may show their accents apart from the
letters. To be safe with such files, put them in a ZIP first.
