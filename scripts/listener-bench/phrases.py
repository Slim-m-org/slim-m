# SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
"""What the synthetic voices say: commands, ordinary talk that must not count, and names."""

POSITIVE = [
    ("mark", ["hey space, mark that"], "mark"),
    ("mark_this", ["hey space, mark this"], "mark"),
    ("bookmark", ["hey space, bookmark that"], "mark"),
    ("clip", ["hey space, clip that"], "mark"),
    ("note", ["hey space, note call the plumber tomorrow morning"], "note"),
    ("late_mark", ["the build numbers look wrong, hey space, mark that"], "mark"),
    ("late_note", ["that was a good point, hey space, note ask Ada about the release"], "note"),
    ("split_mark", ["hey space", "mark that"], "mark"),
    ("pause", ["hey space, pause stream"], "stream"),
    ("play", ["hey space, play stream"], "stream"),
    ("pause_movie", ["hey space, pause the movie"], "stream"),
    ("resume", ["hey space, resume"], "stream"),
]

NEGATIVE = [
    "hey, space it out a bit more", "that clip was really funny", "mark my words, it will rain tomorrow",
    "note that the space is limited", "hey, can you make some space on the drive",
    "I marked the spreadsheet yesterday", "the spacebar on my keyboard is stuck", "hey Mark, did you see that",
    "there is no space left for notes here", "hey, take a note of that", "space, the final frontier",
    "we should mark that down as done", "hey, did anyone mark that ticket", "the notebook has a lot of space",
    "hey Spencer, mark that", "hey Stacey, mark that one for me", "can you clip that video for me",
    "please note the meeting moved", "she said hey and then left", "my space heater broke last night",
    "hey, it's fine, note it later", "the bookmark is on the second page", "hey there, how is everyone",
    "we need more office space", "put a mark next to the third item", "I think the deploy went fine",
    "can everyone see my screen", "let's take a five minute break", "can you play that song again later",
    "I will pause for a second and then carry on", "the stream keeps pausing for me",
    "can you kick the ball over here", "everyone take a time out for lunch", "hey space, kick off the meeting",
    "hey space, time out for lunch", "hey space, we should kick off at noon",
]

NAMES = [
    "Alex", "Sam", "Priya", "Nick", "Ryan", "Mary Ann", "Pixel Fox", "Chloe", "Marcus", "Olga", "Rajesh",
    "Hiroshi", "Jose", "Brian", "Dmitri", "Zoltan", "Siobhan", "Nguyen", "Tobias", "Xavier", "Mia", "Big Dave",
    "Jean Luc", "Lucy", "Katherine", "Sven",
]
