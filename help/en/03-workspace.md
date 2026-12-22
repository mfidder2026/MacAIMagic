---
title: Working in a folder
icon: folder.badge.gearshape
keywords: work folder workspace files write read execute run command rights allow ask deny MACAIMAGIC.md learned sandbox keys passwords internet restore undo put back snapshot git
---
Give the model a folder, and it can really work there: read and write files, run scripts, read log files, and keep improving until things work.

## Choosing a work folder
Click **Work folder** in the chat and choose a folder. It applies to that conversation and is shown at the top of it.

## Rights: R W X
Next to the folder button are three letters. For each kind of action you choose **Allow**, **Ask first** or **Deny**:
- **R – Read**: look at folders and read files (default: allow)
- **W – Write**: create and change files (default: ask first)
- **X – Execute**: run commands, scripts and apps (default: ask first)

With "ask first" a card shows exactly what the model wants to do. Choose **Allow**, **Deny** or **Always in this conversation**.

> The model can only write inside the work folder. A link that points outside the folder does not work.

## Commands run in a sandbox
What the model starts with **Execute** runs in macOS's sandbox, in the Studio too:
- **Writing** works only in the work folder, temporary folders and build caches (Swift, npm, pip, Xcode).
- **Not readable** are your keys (.ssh, the keychain), passwords and sign-ins of programs, browser profiles, mail and messages.
- **Git** works as usual (add, commit, branch, merge), but in a folder that already has git the model cannot change `.git/config` and `.git/hooks`: git starts what they name outside the sandbox. A new `git init` or `git clone` is allowed; afterwards the app switches off hooks and settings that start a program. They stay there with `.macaimagic-off` behind their name.
- **Listing programs** with `ps` works, except the environment of programs (`ps -E`), which often holds keys.
- **Opening** with `open` works for documents, folders, web addresses and installed apps. A script or an app just built starts inside the sandbox.

So a few things do not work: `git push` with your stored login, `brew install`, `npm install -g`, and controlling other apps with AppleScript. Do those yourself in Terminal, or turn off **Run commands in a sandbox** under Settings → Work folder. With **Commands may use the internet** off, a command reaches only this Mac.

## Putting files back
Before and after each step that changes files, the app keeps a snapshot of the work folder. Below the answer you see what changed: click a file for the lines, and **Put everything back** to return the folder to how it was. Open a step to put back only that step.
- Only the files of those steps go back; what you did in other files stays. If you changed a file after that, the app says so first. **Undo** reverses the putting back.
- The snapshots are in a store of the app, separate from your own git, and stay for 30 days. Turn them off or delete them under Settings → Work folder.
- Not kept: files above 50 MB, and folders a build or install makes again (`node_modules`, `.build`, `.venv`). There is no snapshot around a command when the work folder is your whole home folder, or has more than 20,000 files or 1 GB; the answer then says so.

## MACAIMAGIC.md: notes and what the model learns
- A conversation keeps the notes as they were when it began. Then the model does not have to read a long conversation again when a lesson is added. A change counts for new conversations, and for a running one once it has been summarized. If the model should know something right now, say it in the chat.
- Put a file **MACAIMAGIC.md** in the work folder with what the model should know about it, such as how to start an emulator. It is read again for every message.
- After a task of a few steps, the model writes under *Learned* what worked and what did not, so it does not make that mistake again. You can turn this off under Settings → Chat → Work folder.

## Good to know
- Programs with a window (an emulator, an app) are started on their own, so a command's time-out does not close them.
- Commands cannot ask for a password: `sudo` does not work here. For settings that need administrator rights there is *System management*.

## The files beside the chat
The **</>** button next to the working folder at the top of the chat turns on a panel on the right with the folder's files. A folder opens with a click; a file shows its text below the list, read only. What the model writes shows within a second, also in the open file. A binary file (such as a .prg) says "Not a text file"; of a file over 1 MB you see the start. Hidden files and .git stay out. Drag the left edge to make the panel wider.
