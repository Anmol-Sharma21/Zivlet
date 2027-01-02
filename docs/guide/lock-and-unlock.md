# Lock and unlock

Drag files, tap **⌘**, and drop on **LOCK · UNLOCK**.

| File | Protection |
|---|---|
| PDF | AES-256. You choose whether printing, copying and editing are allowed |
| Word, Excel, PowerPoint (DOCX, XLSX, PPTX) | Office's own AES-256 password protection |
| Anything else | The **⌃** wheel's **LOCK** wraps files and folders in an AES-256 ZIP |

- **Suggest** makes a strong password. Copy it somewhere safe before you lock.
- **Unlock** makes a copy without the password. **Change** sets a new one. Both need the current password.
- The original is never changed. Delete it yourself if only the locked copy should remain.

> **Zivlet can't recover a forgotten password.** Nobody can. Keep it in a password manager.

## Good to know

- People who open a locked Office file need an app that supports Office's AES-256 protection, such as Microsoft Office.
- A locked ZIP hides what is in the files, and nothing else. Without the password people can still see their names, where
  links lead, sizes, dates and permissions. For files of 20 bytes or more they also see a checksum of the original
  contents, which is enough to check whether a file is one they already have.
- A locked ZIP holds the files' contents. Tags, Finder comments, custom icons and other extended attributes and resource
  forks aren't put in. Files called `._name`, and a `__MACOSX` folder you lock by itself, are left out and counted in the
  result; `.DS_Store` files are left out without a note.
- PDFs locked with a certificate, and Office files under rights management (IRM), can't be unlocked.

**Limits:** Office files up to 128 MB.
