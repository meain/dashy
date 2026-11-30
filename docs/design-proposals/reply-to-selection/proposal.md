---
title: Reply to selected text in the transcript
status: deferred
created: 2026-11-27
updated: 2026-11-30
area: transcript, composer
summary: Select text in an agent or user message and reply to it, like Claude desktop, including several selections in one message.
decision: Option D for multiple selections (quotes inserted into the composer text as editable blockquotes). Parked for now.
effort: low
---

# Reply to selected text

Today you answer a passage by copying it, pasting it in the composer and typing `> ` by hand. Claude desktop shows a Reply button next to a selection and sends the quote with your text.

## Direction

Selecting text and triggering Reply (floating pill, hover button or a shortcut) inserts the selection into the composer as a markdown blockquote. Several selections can be added, and you write your answer under each one. Nothing new reaches the agent: it receives plain markdown, and the transcript already renders `>` lines as quote blocks. This also works on the phone remote unchanged.

```
> tenant id and region
Does this also apply to eu-west only moves?

> invalidates every entry for that tenant
Too aggressive, scope it to the region.
```

## Why this one

- No new draft state: the draft is text, so editing, reordering and deleting quotes already work.
- Answering point by point is natural.
- Cheapest of the options. The part that needs work is reading the selection: SwiftUI `.textSelection` does not report its range, while the `LinkText` NSTextView path does.

## Rejected for now

- Stacked chips with one reply: the agent cannot tell which comment belongs to which quote.
- Per-quote comment fields in a tray: turns the composer into a form.
- Persistent numbered highlights in the transcript with a pending-comments bar (best fit with review comments, highest effort because highlights must stay anchored while text streams). Revisit if D feels too loose.

## Open questions

- Which trigger first: floating pill on selection, hover button, or a shortcut.
- Whether to show the source (who said it) anywhere.

## Supporting files

- [single-selection-options.html](single-selection-options.html): four ways to reply to one selection
- [multi-selection-options.html](multi-selection-options.html): four ways to reply to several
