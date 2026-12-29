# QuotaBar

A tiny Mac menu bar app that shows how much of your Claude and Codex quota is left.

## Why

I liked [CodexBar](https://github.com/steipete/CodexBar), but it does far more than I need, and it used more CPU
and memory than I wanted from a menu bar app. I only want to know how much is left in my windows, whether I have
any resets, and whether I have any credits. QuotaBar shows that and nothing else.

The menu bar shows the least left in any window, for Claude (C) and Codex (X):

    C 76%  X 100%

Click it for the details. `?` means there has been no reading in the last 30 minutes.

## Build it

You need macOS 14 or newer, Xcode 16 or newer, and to be signed in to Claude Code, Codex, or both.

    git clone https://github.com/rawktron/quotabar.git
    cd quotabar
    ./build.sh
    cp -R build/QuotaBar.app /Applications/
    open /Applications/QuotaBar.app

To start it at login, add it in System Settings → General → Login Items.

## Your logins

QuotaBar reads the logins that Claude Code (in your Keychain) and Codex (in `~/.codex/auth.json`) already saved.
It sends them only to Anthropic and OpenAI, to ask for your usage, and never changes or stores them. If a login
expires, open that tool to refresh it.

It checks every 5 minutes, and when you open the menu. The usage endpoints are undocumented, so they could
change and break this.

This is not affiliated with Anthropic or OpenAI. Thanks to CodexBar, which was the reference for those endpoints.
