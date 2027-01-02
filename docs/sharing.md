# Sharing the iPhone

Let a person you name watch your iPhone in their browser. They install nothing. They can only watch: nothing they click or type reaches the phone. They see everything on the screen, messages and codes included.

Guests reach your Mac through a [relay](relay.md) or your own public address ([public mode](public-mode.md)). The picture is encrypted from your Mac to their browser; a relay passes it on and cannot read it.

## Share it

1. In the mirroir menu, choose **Share this iPhone…**, type a name and how long: 8 hours unless you say otherwise, 30 days at most.
2. Send the link yourself. It works for one browser, for a day at most, and the link alone lets nobody in.
3. Call the person. They open the link and press **Continue**; their page shows a mark, such as `R7`.
4. Choose **Check and let in…**. If their mark is the one your Mac shows, read them the six-digit code. They type it, and watch.

Another mark means somebody else has the link: read nothing out, and press **Refuse**. A link opened in two browsers, or five wrong codes, cancels the link; the share stays, and you can make a new link.

Their browser may come back until the share ends. One browser and one page watch at a time for each person. A page out of sight for five minutes disconnects, and comes back when it is looked at.

## See who watches, and end it

- **In the mirroir menu:** who is watching, since when and until when. **End** ends one share; **Stop all sharing…** ends them all. **Manage sharing…** shows what happened: when they connected, for how long, wrong codes, another connection taking over.
- **From anywhere:** `https://<your Mac's address>/owner/sharing`. Sign a browser in with a code from your Mac, and it can see the same and end shares while the Mac is connected. It cannot share, give more time or let anyone in. A sign-in lapses after 30 days unused and 180 days in all; **Your browsers**, in the Sharing window, signs one out. Don't sign in on the iPhone you share: people who watch it would see the page.

Ending a share closes the person's connection and drops the picture still on its way. `mirroir pause` does not end a share: people go on watching.

If the Mac cannot save an end, for example because its disk is full, mirroir says so first. Nobody can watch while it runs, but the share could come back after a restart. Free some space, then press **End again**.

## In a terminal

`mirroir-mcp relay`, then `g`, shares, lets people in, gives more time, makes a new link and ends. It also shows the code that signs a browser in. As commands:

| Command | Does |
|---|---|
| `mirroir-mcp share add <name> [--for 2h]` | Share with someone and print their link, once |
| `mirroir-mcp share admit <name>` | Wait for them, and show the mark and the code. The code works only while this runs |
| `mirroir-mcp share list` | Who it is shared with, and who is watching |
| `mirroir-mcp share link <name>` | Make a new link; once it is used, the browser they use now is disconnected |
| `mirroir-mcp share extend <name> [--for 2h]` | Give more time, counted from now |
| `mirroir-mcp share end <name>` | End one share |
| `mirroir-mcp share stop` | End every share |
| `mirroir-mcp auth approve` | Show the code that signs a browser in as you |
| `mirroir-mcp auth list` / `auth revoke <id>` | List the browsers signed in as you, or sign one out |
| `mirroir-mcp auth revoke --all` | Withdraw every application, end every share and sign out every browser |

Times are a number and `m`, `h` or `d`. Ending works also when `serve` is not running.

## What is kept

In `~/.mirroir-mcp/sharing/`, readable by you only: the names, the times, each guest's browser and address, and what happened. Links, codes and cookies are not in it; what is needed to recognise one is a hash. Fourteen days after a share ends (`activityLogRetentionDays`), its name, address and hashes are deleted within the hour, or as soon as mirroir runs again. Guests are told that you see when they connect, for how long, their browser and their address.

## What it does not protect against

- **A guest can record what they see.** Ending stops what comes next, not what they saw.
- **Notifications show too.** A Focus on the iPhone hides them.
- **Whoever you read the code to gets in.** The mark ties the code to one browser; the call is how you know the person.
- **Programs running as you on the Mac** can share, and read the codes.
- **Going back to a mirroir that has no sharing ends nothing.** Live shares stay in the folder and work again after an update, until their time is over. Run `mirroir-mcp share stop` first.

**Tested so far:** two browsers, Chrome and WebKit, watching a fed picture through the real HTTPS listener, with the code, the owner's page and one share ended while the other goes on. The same test runs on every change with a stand-in for the iPhone on the screen. **Not yet tested:** a real iPhone, and guests through a relay on the internet.
