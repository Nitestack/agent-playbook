# Tried and not adopted

Skills and rules that were tested and left out. Read this before you propose one again, and test it again only when the models or the evidence have changed.

| Date | Idea | Why it looked useful | Result |
|---|---|---|---|
| 2026-12-22 | A skill for status reports, decision lists and time estimates to the owner (479 words) | The most frequent requests and complaints in a month of the owner's messages | Three Claude Opus 5.6 agents without it already put the answer and the bad news first, asked decisions in plain words with a recommendation, and based the time on earlier tickets. Three with it did the same in about 20 percent more words. Read side by side, not graded. The one useful part, what a question to the owner must contain, went into `orchestrate`. |
| 2026-12-22 | `orchestrate`: check soon after a start that a run has produced something, close the standard input of command-line agents, and try a command before handing it to the owner | Three reviews waited for input for most of an hour while they were reported as running, and a command given to the owner could not work on their machine | Three Claude Opus 5.6 agents with the old skill and three with the new rule answered five situations. All six closed the input, checked for progress after a few minutes, treated the overdue reviews as stuck and tested the command first. Read side by side, not graded. The questions pointed at the problem, so they do not show whether an agent thinks of it in the middle of a long run. |
