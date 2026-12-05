# Sprint 3 Report (November 9, 2026 -- December 15, 2026)

<!-- [YouTube link of Sprint 3]() -->

## What's New (User Facing)

- Scripts can now be imported following a JSON file structure
- Admin invite command and copyable setup links
- Hyperlinked text is now underlined throughout the application
- Patient body marks are now red circled (were hearts)
- Patient age now remains constant regardless when script is downloaded (dob year changes dynamically)

## Work Summary (Developer Facing)

This sprint, our team focused on making the platform more useful for the VCC's migration and everyday script management. To support the transition, we added JSON-based script imports and made onboarding easier with an admin invite command and copyable setup links. We also improved the everyday experience by underlining hyperlinks, changing patient body marks from hearts to red circles, and ensuring patient ages remain consistent when scripts are downloaded. Together, these updates bring the platform closer to being ready for the client to use as its primary script management tool. We learned that preparing a platform for adoption means balancing migration tools with usability improvements that support day-to-day work.

## Unfinished Work

We were unable to fully finish the script export to JSON system due to its high system complexity as well as it being a lesser priority for our client at the moment, when compared to the script import system.

## Completed Issues/User Stories

Here are links to the issues that we completed in this sprint:

- [Improve Login System for Hosting](https://github.com/AndrewN4675/VCC-Script-Management/issues/37)
- [Script JSON Import](https://github.com/AndrewN4675/VCC-Script-Management/issues/35)
- [Patient Age from Birth Day/Month](https://github.com/AndrewN4675/VCC-Script-Management/issues/11)
- [Hyperlink Hover Underline](https://github.com/AndrewN4675/VCC-Script-Management/issues/15)
- [Symptom Diagram Dots](https://github.com/AndrewN4675/VCC-Script-Management/issues/14)

## Incomplete Issues/User Stories

- [Script JSON Export](https://github.com/AndrewN4675/VCC-Script-Management/issues/36)
  - High implementation complexity, and lower priority from client compared to the script importing system

## Code Files for Review

All files which were actively developed on during this sprint are available through the following pull requests:

- [UI Changes: Symptom location dots + underline hyperlinked text](https://github.com/AndrewN4675/VCC-Script-Management/pull/30)
- [Admin invite command and copyable setup links](https://github.com/AndrewN4675/VCC-Script-Management/pull/31)
- [Addded functionality for JSON exports. Import still needs work](https://github.com/AndrewN4675/VCC-Script-Management/pull/32)
- [Date of birth](https://github.com/AndrewN4675/VCC-Script-Management/pull/33)
- [Host server setup](https://github.com/AndrewN4675/VCC-Script-Management/pull/34)

## Retrospective Summary

Here's what went well:

- Succesfully delivered 5 features that were at the top of the clients requests
- Teamwork was much smoother and each person understanded their role and expectations for the sprint
- Increased comfort working in the system now with more knowledge of its structure and design

Here's what we'd like to improve:

- Time management: a big improvement over Sprint 2, but some features still landed close to the deadline, which left less time for client feedback
- Code review consistency: ensuring that 2 other teammates review a PR before it is merged to the main branch, and in a timely manner
- Documentation: knowledge about new features (like JSON import and host setup) mostly lives with the person who built them

Here are changes we plan to implement in the next sprint:

- Build on this sprint's time management gains by setting internal feature deadlines about a week before the sprint ends, so the client can review features early
- Message our team's chat when a PR is created so teammates are immidietly made aware so that PRs can be reviewed quickly and by multiple people
- Write a short README or usage note with each new feature, so any team member can support or extend it
