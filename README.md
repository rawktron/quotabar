# QuotaBar

A menu bar app that shows how much Claude and Codex quota is left. Nothing else.

- `C 76%  X 100%`: the least left in any window for Claude (C) and Codex (X). `?` means no reading in the last 30 minutes.
- The menu shows each window, weekly pace, limit resets, and extra usage or credits.

## Build

    ./build.sh
    open build/QuotaBar.app

## Check

    swift test
    build/QuotaBar.app/Contents/MacOS/QuotaBar --print               # fetch once, print what the menu shows
    build/QuotaBar.app/Contents/MacOS/QuotaBar --snapshot menu.png   # open the real menu, save a picture, quit

## How it works

It makes one small request per provider every 5 minutes, and when the menu opens if the data is over a minute
old. It stops while the display sleeps. After a rate limit it waits at least 15 minutes.

It reads the logins Claude Code (Keychain) and Codex (`~/.codex/auth.json`) already keep, and never renews or
changes them. If one expires, open that tool to refresh it.

The usage endpoints are undocumented and can change. [CodexBar](https://github.com/steipete/CodexBar) (MIT) was
the reference for them.
