# Bulk Mail

Bulk mail sending made really easy.

Bulk Mail builds a send queue from your bags and mails it for you, as many mails as it takes. Its AutoSend rules decide which items go to which character, so sending everything you gathered to the right bank alts is one click: open the mailbox, check the queue, press Send.

It works on Retail and the Classic flavors, and pairs with [Bulk Mail Inbox](https://github.com/Addons-By-Neotron/BulkMail2Inbox) for receiving.

## Key features

* **AutoSend rules.** Send items to a character by item, by type (for example Trade Goods > Cloth), or by equipment set. Items matching a rule are queued automatically when you open the Send Mail tab.
* **Several recipients in one go.** The queue is split by recipient and into as many mails as needed, 12 items per mail.
* **Exclusions.** Exclude items per destination, or globally so they are never auto-sent. Minimum quality settings keep junk and low-level gear out.
* **Default destination.** Queue items by hand and they go to your default destination, or to whoever is in the To: field.
* **Quick queueing from bags.** Alt-right-click an item to add or remove it, Alt-left-click to add or remove every stack of that item. Or drop items on the queue.
* **Rules editor.** One window for destinations, include and exclude rules, with search, item types, bags and equipment sets as sources.
* **Rules shared across factions** (Retail): one set of rules for your Alliance and Horde characters on a realm.
* **Safety.** Asks before sending to a character that is neither yours nor an AutoSend destination. Name suggestions can be limited to your own characters.
* **Sink characters.** Turn automatic queueing off on the characters that receive everything.

## Modern send queue window

The default for new installs. If you used Bulk Mail before, you keep the classic queue until you switch with the Modern / Classic button or in the options.

* **Grouped by recipient**, with stacks, mails and postage for each, and a Send button per recipient. Also by item, or as a flat list.
* **Why each item is queued**: the matching rule, the default destination, or the To: field.
* **Identical stacks combined** into one row; expand to see each one.
* **Items without a recipient** are shown in their own group instead of failing at send time.
* **Send gold.** Queue an amount for a character, or keep an amount and send the rest. Tick Always to make it a rule: every mailbox visit queues everything above the amount you keep.
* **Progress and Cancel** while sending.
* **Send log.** What was sent, to whom, and why a mail was refused. A refused mail no longer stops the run: its items stay queued and the other recipients still get their mail.

The classic queue is a compact list next to the mail frame.

## Options

Open with `/bm` or `/bulkmail`.

* AutoSend rules editor and default destination.
* Send queue window style, scale, font, size and free positioning.
* Attach multiple items per mail, or one item per mail.
* Minimum item quality for automatic sending.
* Confirmation before mailing other players.

## Credits

Originally written by hyperactiveChipmunk. Maintained by NeoTron.
