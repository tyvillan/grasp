# Accessibility manual check

About 35 minutes. It covers only what the automated tests can't: what VoiceOver actually says, and how the screens behave under a real finger and real gestures. Use a throwaway profile (iPhone: Settings → Switch Profile → New profile; Mac: the profile menu → Switch profile → New profile; then import a few notes), never your real library: rating cards and answering tests write to it.

Mark each line ✅ or note what happened.

## Setup (3 min)

- **iPhone:** Settings → Accessibility → VoiceOver on. Add VoiceOver and Larger Text to the Accessibility Shortcut (triple-click the side button).
- **Mac:** VoiceOver on with ⌘F5. GRASP's Mac app doesn't follow Dynamic Type, so only the VoiceOver parts apply there.
- Speaking rate around 50%, so doubled speech is easy to hear.

## 1. Flashcards (6 min, iPhone then Mac)

Open a deck → **Study**.

| # | Do | Expect |
|---|---|---|
| 1.1 | Swipe to the card. | "Question: ‹front›", then the understanding level, "button", "Shows the answer". |
| 1.2 | Double-tap the card. | The answer appears with no flip animation. **The answer is spoken once**, not twice. |
| 1.3 | Swipe away and back to the card. | "Question: ‹front›. Answer: ‹back›". The full card, read once. |
| 1.4 | Swipe up or down on the card (rotor actions). | "Needs Review" and "I Know This" are offered. Pick one: the next card comes up. |
| 1.5 | Find the counter at the top right. | "‹n› of ‹m› cards done". |
| 1.6 | Swipe through the whole screen. | No "Space", "1" or "2" key hints are read. |

If 1.2 speaks the answer twice, note which voice came first (the announcement or the card's label) and on which device.

## 2. Learn and Test answers (7 min)

Start **Learn**, then a **Test** with Multiple choice on.

| # | Do | Expect |
|---|---|---|
| 2.1 | Swipe through the options. | "Choice A: ‹text›, button", "Choice B: …". Each option is one element, not a letter and then the text. |
| 2.2 | In Learn, double-tap an option. | It reads as **selected**. Double-tap it again: no longer selected. |
| 2.3 | Submit a wrong answer. Swipe through the options. | Yours: "Your answer, wrong". The right one: "Correct answer". The others: nothing extra. |
| 2.4 | Answer one right. | "Your answer, correct". |
| 2.5 | In Test, answer by double-tapping. | The same outcome wording as 2.3 and 2.4. |
| 2.6 | A True/False question. | "True" and "False" read as buttons, and the result is announced. |
| 2.7 | A written question: type, then submit. | The field is labelled. "I actually got this right" is reachable after a wrong verdict. |
| 2.8 | Progress bars (Test progress, Score). | Each says what it measures and a percentage. |

## 3. Tab bar and navigation (4 min, iPhone)

| # | Do | Expect |
|---|---|---|
| 3.1 | Swipe across the tab bar. | Today, Courses, Calendar, Settings, Search; the current tab reads as selected. |
| 3.2 | Larger Text at the largest size. Long-press a tab. | The large content viewer shows the tab's icon and name. |
| 3.3 | At the largest size, look at the tab labels. | One line each, nothing cut off. |
| 3.4 | Deck screen at the largest size. | The Study, Learn and Test pills fit; "Continue" appears whole when a test is unfinished. VoiceOver reads the full title ("Continue test, 0/10"). |
| 3.5 | Icon-only buttons (More, Add, Close, Sort). | Each has a spoken name, never "button" alone. |

## 4. Calendar rows (4 min, iPhone, then 4.3 on the Mac)

Add two exams in the throwaway profile first.

| # | Do | Expect |
|---|---|---|
| 4.1 | Swipe onto an event row. | One element: title, time, course. Not three separate stops. |
| 4.2 | Larger Text at AX3 and above. | The time moves under the title. No word is broken in half. |
| 4.3 | Mac: the calendar's arrows and a day's + button. | Named: "Previous week" or "Previous month", "Next week" or "Next month", "Add an event on this day". |

## 5. Sheets close with the escape gesture (4 min)

The escape gesture is a two-finger Z scrub on iPhone. On the Mac it's VO+Escape or Escape.

| # | Sheet | Expect |
|---|---|---|
| 5.1 | Test setup | Closes; nothing starts. |
| 5.2 | Leave the test (the Save or Discard sheet) | Closes and returns to the question; the test is still there. |
| 5.3 | Write a question / Generate questions | Closes without saving. |
| 5.4 | Import (file or photo) | Closes; nothing imported. |
| 5.5 | Settings → AI | Closes. |
| 5.6 | Focus timer settings | Closes; the timer is unchanged. |

## 6. Reduce Motion (2 min)

iPhone: Settings → Accessibility → Motion → Reduce Motion on. Then study three cards and answer two Learn questions.

- Cards fade instead of scaling, and the counters change without counting up.
- Nothing slides in from the side.

## 7. Sample notes and tour (5 min)

Use a new local profile with nothing imported, so the sample is offered. Start the tour from the welcome step.

| # | Do | Expect |
|---|---|---|
| 7.1 | Swipe through the tour's welcome step. | After the step count, title and body, VoiceOver reads "Try it on six sample cards about how memory works, or take the tour without them." |
| 7.2 | Swipe to the three choices, then double-tap **Try sample notes**. | "Try sample notes", "Tour only" and "Skip" each read as a button. After the double-tap you hear "Loading sample", then focus lands on the tour card at the deck tabs. |
| 7.3 | Skip the tour on another new profile. Find the empty library card (Mac: Home; iPhone: Today, then Courses). | Its heading ("New here? Try sample notes"), then the text, then the button, in that order. |
| 7.4 | With the sample loaded, swipe onto it in the sidebar (Mac) and the course list (iPhone). | "How Memory Works" with "Sample course" read once, not twice. |
| 7.5 | Choose **Remove sample**. | VoiceOver says something about the Undo bar. Undo can be reached and activated within its 8 seconds. |
| 7.6 | Activate **Undo**. | The sample course and its cards come back. |

## Record

| Date | Device and OS | Text size | Failures (section.number) | Notes |
|---|---|---|---|---|
|  |  |  |  |  |
