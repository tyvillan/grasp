# Testing GRASP with new students

A plan for 3 to 5 sessions of about 30 minutes each, with students who have never seen GRASP. The aim is to find where a new student gets stuck, not to demo the app or teach it.

## Who to recruit

- 3 to 5 current students, each taking at least one course with lecture notes or slides they could study from.
- Mix them: at least one who uses flashcards (Anki, Quizlet), one who doesn't, and one who mostly studies on a phone.
- Nobody who has seen GRASP, watched you build it, or is in this repo's group chat. Friends are fine if they haven't.
- Ask them to bring one lecture's notes or slides as a PDF or Word file. Have a spare lecture file ready for anyone who forgets.

## Which build, and keeping their data out of yours

- **Use your own device.** Run the session on your Mac, or on your iPhone, signed in to nothing. The iPhone build is signed with a personal team and expires after 7 days, so don't install it on a student's phone. Build the Mac app from `main` with `./build.sh`.
- **One fresh local profile per student.** Before each session, open the profile picker (Mac: the profile menu → Switch profile; iPhone: Settings → Switch Profile) and make a **New profile** named "Test 1", "Test 2" and so on. Don't sign in. A local profile has its own database and never syncs, so nothing touches your library or account.
- **Run every session with no AI set up.** Cards come from the rule-based parser and overviews are unavailable, which is what a brand-new student sees. If you want to test AI features as well, run that as a separate second task.
- **Expect the sample notes offer.** Since Dec 17, a fresh local profile offers **Try sample notes**: a card on Home (Mac), on Today and Courses (iPhone), and the main button on the tour's welcome step. Leave it as it is. Don't hide or skip past it for them; whether they take it, and whether they find their way back to their own lecture, is part of what you're testing.
- **After the session,** delete the test profile. Keep only your notes and the feedback they sent.

## The script

Read this word for word, then stop talking.

> "Thanks for helping. I'm testing the app, not you, so there are no wrong moves. If something is confusing, that's exactly what I need to find. Please think out loud as you go: say what you're looking for and what you expect to happen. I won't help unless you're completely stuck.
>
> Here's the task: **get cards from this lecture and study for ten minutes.** Tell me when you think you're done."

Then:

- **Don't** point, explain features, or say what something is called. If asked "what does this do?", reply "what do you think it does?"
- If they've been stuck for 2 minutes, give one hint and note it as a **rescue**, with what you said.
- Start a timer at "Here's the task". Stop at 20 minutes even if they aren't done.
- At the end, ask three questions and nothing else: "What was the most confusing moment?", "What did you expect to be able to do that you couldn't?" and "Would you use this for your next exam? Why or why not?"
- Then hand them the device for the feedback sheet (below).

## What to watch for and write down

Write down what they do, not what you think it means. Note the minute each time.

- **Stalls:** pauses of more than about 5 seconds, scrolling back and forth, hovering without tapping. Note the screen and what they seemed to look for.
- **Misreads:** a label or message they understood differently from what it means. Write their words exactly ("I thought Learn would teach me the lecture").
- **Wrong taps:** what they tried to tap or click that does nothing, or does something else. These show what they expected to be there.
- **Workarounds:** going the long way round, for example making cards by hand because they didn't find the import.
- **Errors and dead ends:** any error message, empty screen or spinner they don't understand.
- **Moments of success:** when something clicked ("oh, it made the cards for me"). These tell you what not to change.
- **Milestones**, with times: first import started, first card seen, first card studied, ten minutes of studying reached. These count their own lecture only, not the sample.
- **Sample detour:** did they load the sample notes, at what minute, how long they spent in them, and whether they then found the import on their own. Three minutes in the sample without starting an import counts as a stall. If they still haven't found the import after five minutes in the sample, give one hint and log it as a rescue.

## Session sheet

Copy this table for each session.

| Field | Notes |
|---|---|
| Session no., date, device (Mac or iPhone) |  |
| Student: year, major, uses flashcards now? |  |
| Lecture file and type (PDF, Word, slides) |  |
| AI set up? (yes or no) |  |
| Loaded sample? (minute, time spent) |  |
| Time to first import started |  |
| Time to first card on screen |  |
| Time to first card studied |  |
| Reached ten minutes of studying? |  |
| Rescues (minute: what you said) |  |
| Stalls (minute, screen: what they looked for) |  |
| Misreads (exact words) |  |
| Wrong taps (minute, screen: what they tried) |  |
| Errors or dead ends |  |
| Success moments |  |
| Answers to the 3 closing questions |  |
| Feedback sent? |  |

## The feedback sheet at the end

On the Mac it's **Help → Send feedback** (also in Settings); on the iPhone it's **Send feedback** at the top right of Settings.

- Ask them to pick the kind of feedback, give a rating, and write one or two sentences in their own words.
- Have them turn on **Send anonymously**, so no name or email goes with it.
- Leave the screenshot off unless they want to show a particular screen. Tapping "What gets sent" shows exactly what goes, and it never includes notes, cards, answers or course names.
- Don't read over their shoulder while they write.

## Turning notes into a ranked list

Do this after the last session, in about an hour.

1. **One problem per line.** Go through every sheet and write each stall, misread, wrong tap, error and rescue as one sentence about the app, not the person. For example: "The import button isn't recognised as the way to add notes."
2. **Merge duplicates.** Combine lines that describe the same problem, and keep a count of how many students hit it.
3. **Score severity** for each problem:
   - **3:** blocked the task, or needed a rescue;
   - **2:** cost more than a minute, or led to a wrong idea of what the app does;
   - **1:** a brief stumble they recovered from alone.
4. **Rank** by students affected × severity, highest first. Break ties by which comes earlier in the task, since an early problem stops everything after it.
5. **For the top five,** write what you saw, the quote that shows it best, and a guess at the fix. Keep each fix separate from the evidence.
6. **Check the feedback sheets** against the list. Anything there that you didn't see in a session goes in as its own line, marked "reported, not observed".

Problems hit by one student at severity 1 go at the bottom. Fix them only if they're cheap.
