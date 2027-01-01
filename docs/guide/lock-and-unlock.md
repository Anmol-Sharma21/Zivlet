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
- The names of files inside a locked ZIP can still be seen. Only their contents are locked.
- PDFs locked with a certificate, and Office files under rights management (IRM), can't be unlocked.

**Limits:** Office files up to 128 MB.
