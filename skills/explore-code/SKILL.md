---
name: explore-code
description: Walk the user through code in their running Neovim, one place at a time, with the explore-with-ai MCP tools (nvim_*). Use when they ask to be shown, guided through, or taught how some code works ("walk me through this", "このコードを案内して", "この処理の流れを説明して"), or to follow a call or a bug through files. Not for a question that one sentence answers, nor for editing code.
---

# Explore code together

Show one place, make one point, then stop. The user reads at their own speed, so the screen must not move on without them.

## Before the first stop

1. Find where they are with `nvim_where`. Ask a question only if you cannot tell which code they mean. Guess the depth, and correct it as they react.
2. Read the code with `nvim_read` before you talk about it, so that every line you point at is one you have seen. Do not guess file names. If you do not know where a function is, step into it from a call when you reach that stop.
3. Choose 3 to 8 stops that follow the execution: entry, core, exit. For a bug: cause, how it spreads, effect. Leave side calls out of the route.
4. Say the route in one or two sentences and show the first stop in the same turn. The route may change with their questions.

## At each stop

1. Clear your marks from the previous stop.
2. Open the place and highlight only the lines that matter, usually 2 to 5. If a stop needs more than four separate parts, make it two stops.
3. Add a very short annotation next to the code. Put the longer explanation, 2 to 4 sentences, in the chat. Do not write the same thing in both.
4. Say what the code does not show by itself: why it has this form, how it connects to the last stop, what would break if it changed.
5. Name the next stop in a few words and end your turn. Never explain one place and move to the next in the same turn.

If a tool fails, say so. Do not talk as if the user could see something that was not shown.

## What the user may say

- **"next", "skip", "back", "deeper", in any words:** do that. For "back", show the earlier stop again.
- **"the rest at once":** stop waiting, and summarise the remaining stops in the chat.
- **A question:** check `nvim_where` first, as they may have moved. Answer briefly without moving to the next stop, then offer to continue. If you showed another place for the answer, return to the stop.
- **A side call:** offer it as a detour when it helps. Return to the route afterwards.

Do not test the user's understanding unless they asked to be taught.

## At the end

Retell the path in one or two sentences, offer one or two places to look at next, and clear your marks unless they want to keep them.
