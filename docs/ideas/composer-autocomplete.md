# Autocomplete in the message box

Status: scrapped (tried November 2026, removed again). Revisit only with a better model or a different approach.

## Idea

Predict what the user is about to type in an agent's follow-up composer and show it as grey ghost text after the caret, Tab to accept. Two parts:

- Finish the sentence being typed, including a half-typed word.
- With the box empty and the agent idle, offer a whole short reply before the first keystroke ("Use websocket", "Add dependency").

The motivation was the inline prediction macOS shows in web text fields (gloss's comment popover), which the native composer doesn't get.

## What we tried

- System inline prediction on the composer's `NSTextView`: `inlinePredictionType = .yes`, plus `isAutomaticTextCompletionEnabled`, autocorrect and text replacement. Nothing appeared.
  - The composer measures its height through `tv.layoutManager`, which drops the view to TextKit 1. We guessed inline prediction needs TextKit 2 and measured through `textLayoutManager` instead. Still nothing, and it was never confirmed either way.
  - What gloss does is not custom: it is WebKit's own text input in a `<textarea>`. `autocomplete="off"` doesn't switch it off.
  - The system's predictor is private, so an app can't feed it suggestions.
- Apple's on-device model (`FoundationModels`, macOS 26+) with our own ghost text drawn in `SubmitTextView`. Debounce 350 ms, cancel on keystroke, Tab accepts, Esc dismisses.
  - Works end to end and is quick once warm, about 0.5 to 0.7 s. The first call is slower, about 2.5 s, so prewarm on focus.
  - The framework has no completion API. `UseCase` has only `.general` and `.contentTagging`, so it is a chat model driven with a prompt.
  - `@Generable` guided generation needs a macro plugin that ships only with Xcode, so it isn't usable here.

## What didn't work

- Plain instruction, "reply with only the words that come next": the model answered or obeyed the text ("diff --brief" after "summarise the diff"), echoed the input, or wrote a different sentence.
- Mid-word completion: the model often ignored the unfinished word ("flak" gave " failures", "autocompl" gave " completion feature").
- Asking for the whole last word restated: works when the text ends in a partial word, but the model skips it when the last word is complete, so the join breaks.
- Better: give the unfinished word on its own line and reply as `<word completed>|<next words>`, with few-shot examples. Joins became right ("flak" gave "y on CI", "mess" gave "age to the team"). A reply whose word doesn't start with the typed letters is thrown away, so a bad guess never garbles the text. Cleanup that helped: drop trailing "on the", drop replies that repeat three or more words of the input, stay quiet after a "?".
- Giving it the agent's last message and the user's previous message helped a lot ("go with the web" gave "sockets and test the connection").
- A whole reply for the empty box from our own prompt: didn't answer the agent's question and wrapped output in tags. The existing `Summarizer.replies` prompt did better on the same agent messages.

## Why it was scrapped

Even with context the suggestions were mostly filler or generic. The model is small, mid-word guesses are often wrong, whole-word endings drift ("Now" gave " ready for review"), a complete word gets extended ("load" gave "ing function"), and it never knows the project. The partial-word join was the one thing it did well, and not enough to be worth a model call on every pause.

## If this comes back

- A stronger model (a larger local one, or the agent's own model with a cheap fast path) before more prompt work.
- Constrain partial words with `NSSpellChecker.completions(forPartialWordRange:...)` or a project identifier list, and use the model only for what follows.
- Settle whether `NSTextView` inline prediction works at all (TextKit 2, a text view created with `usingTextLayoutManager: true`, never touching `layoutManager`) before building anything custom.
- Only the empty-box suggestion, reusing the card's reply pills, is the cheapest slice and had the best results.
