# Rap on your other devices: the master to-do

Everything between today and "full remote control of Rap from the iPhone, shipped", in one
list to tick off. Started 2026-12-23, at `c4820bc` on `link-host`.

- **Row numbers** (#13) are rows of `docs/IPHONE-PARITY.md`, which says what each one needs.
- **Who:** *Owner* (Marty), *Rap* (Rap's agent), *Link* (rap-link's agent).
- **The order of the sections is a proposal.** Sections 1 and 2 are next whatever is decided;
  the owner sets the order of 3 to 9. Each section gets a written plan, approved before
  anything is built, as milestone 1 did (`docs/IPHONE-MILESTONE-1.md`).
- Tick a box in the commit that finishes it, with the commit or date after it.

## Done

- [x] **Milestone 1** (steps A–H): the list of conversations, the transcript, send and
      interrupt, model and mode, request cards, "needs you" notifications that open the
      card and are taken down when answered on the Mac. Passed on the owner's phone,
      2026-12-23. 26 parity rows covered.
- [x] A long conversation opens in about 1.5 s (`86dd018`).
- [x] Decided: no Approve or Deny on a notification. Decided: one switch on the Mac, no
      list of devices (#78a).

## 1. Close out milestone 1

- [ ] Earlier rows loading by themselves, under a finger, at `c4820bc`: no jump, and does a
      coast stop at a load? *Link, Owner*
- [ ] The replay's holds no longer grow, on the phone. *Link*
- [ ] Rap Debug's own window streams as before after the shared transcript change. *Owner*
- [ ] A prompt queued on the phone while a turn runs. *Link, Owner*
- [x] Settings ▸ Devices no longer promises "other Macs": it says "your other devices with
      Rap", and lists who is connected now, a row each with the device's kind (iPhone, iPad,
      Mac) and whether its app is open or in the background. 2026-12-23. *Rap*
- [ ] The streaming reply is slightly jumpier than the Mac's: left until there's been real
      use, then looked at again. *Owner to say*

## 2. Real use, before anything ships

- [ ] A week or so of the owner's actual work done in Rap Debug on the MacBook Air, with the
      phone. What's wrong or missing goes into this file. *Owner*
- [ ] Rap Debug on the MacBook Pro, switch on: the phone lists both Macs and follows
      conversations on each. Never tried with two. Needs a build made on the Pro. *Owner, Rap*
- [ ] On cellular, away from home, for a day. *Owner*
- [ ] Merge `link-host` to `main` once the three checks at the top of section 1 pass. The
      push publishes a release (the link stays Debug-only in it). *Owner's yes each time*

## 3. Start and steer conversations from the phone (proposed milestone 2)

What turns the phone from following the Mac's conversations into starting its own.

- [ ] The agents that are on, and each one's models, askable before a conversation exists
      (#76, the part #13 needs)
- [ ] New conversation: project, agent, model, reasoning, mode (#13, #12)
- [ ] Another agent before anything is sent (#43)
- [ ] Continue in a new tab with another agent or model (#53)
- [ ] Fork from a reply (#52)
- [ ] Close a conversation, with the Mac's confirmation when it's running (#10)
- [ ] Rename a conversation (#11)
- [ ] Choose the reasoning level (#41)
- [ ] Small fields that ride along: how full the context is (#28), carried items greyed
      (#21), Remote Control on and off (#44)

## 4. Everything a request can ask (small)

- [ ] "Deny and tell Claude what to do instead", typed (#48)
- [ ] Several questions, several answers, or an answer typed (#51)
- [ ] Slash commands: the list, and that one sent from the phone does what it does on the
      Mac (#38)
- [ ] Stop a background task (#30)

## 5. Projects, worktrees and tabs

- [ ] Every project, its group, order and branch, with worktrees under it (#2, #6)
- [ ] The phone's own navigation between projects (#3)
- [ ] The tabs of a project and what each holds (#9)
- [ ] New project, choosing a folder on the Mac (#4)
- [ ] Rename, reorder, group and remove projects and groups (#5)
- [ ] New worktree; remove one, with its warning (#7, #8)

## 6. Done, failed, and what you haven't looked at

- [ ] **rap-link:** a notification with no choices (a title, a line, the conversation to
      open). Everything else here waits on it. *Link*
- [ ] Done: a conversation finished while you weren't looking (#70)
- [ ] Error: a conversation failed (#71)
- [ ] The dropdown on the phone: Attention, Error, Done and Working across every project,
      cleared by looking (#74)

## 7. Git

- [ ] Branch, changed files, commits to push (#54, #58)
- [ ] A changed file's diff (#56)
- [ ] Commit with Claude's drafted message, push, pull, check the remote (#55)
- [ ] File paths in a reply are links to the file's diff (#25)

## 8. Terminals (large)

- [ ] **Owner decides a terminal's size:** the phone views it at the Mac's size, or the
      phone resizes it and the Mac follows (#61)
- [ ] See a terminal live, drawn by the Mac's engine on the phone (#59)
- [ ] Type into it: keys, control keys, paste, a key row (#60)
- [ ] New terminal (#62); scroll back (#63); select and copy (#65)
- [ ] What's running in it, and its name (#64, #66)
- [ ] Its notifications: blocked, error, done, and the ones a program asks for (#72, #73).
      Needs section 6's rap-link notice.
- [ ] Agent setup: installed, new enough, signed in, and fixing it in a terminal (#77)
- [ ] The settings that change what a remote action does (#76 rest, #68)

## 9. Images (large)

- [ ] Attach images to a prompt from the phone, in parts (#37)
- [ ] Images in a prompt shown in the transcript (#22)

## 10. Ship it: the release Rap and the phone app in Production

Not before a stretch of real use (section 2) and section 3: once in Production, what's
stored in iCloud can be added to but never removed or retyped. The checklist is in rap-link's
`docs/ICLOUD-SCHEMA.md`.

- [ ] Rap's own iCloud container (today both apps share `iCloud.dev.maclink` with the test
      apps). *Owner, in the developer account*
- [ ] Both apps run once in Development against it, then the schema deployed to Production.
      *Owner, Rap*
- [ ] The release Rap: iCloud entitlement and a Developer ID profile that carries it; the
      switch in Settings for everyone, off by default. *Owner, Rap*
- [ ] The phone app: production push, an App Store Connect record, TestFlight. *Owner, Rap*
- [ ] End to end with both on Production: a TestFlight phone against the release Rap. *All*
- [ ] Production quotas for this traffic, measured. *Link*
- [ ] App Store review of the phone app, if it's to be public and not TestFlight only.
      *Owner decides*

## 11. After it works

- [ ] The phone's look. Today it's the Mac's Monospace look in one column; the owner has
      ideas. *Owner, then Rap*
- [ ] Security tightening (Face ID to open, and the like). The owner's stated order: after
      it works.
- [ ] A Mac as a remote control for another Mac. Not built and not planned: only the phone
      app is a client. *Owner decides whether*
- [ ] iPad layout. Not looked at.

## For the owner to decide

- [ ] The order of sections 3 to 9.
- [ ] A terminal's size (#61), before section 8.
- [ ] The four exclusions marked "(owner to confirm)": arranging panes and windows (#15),
      opening a file on the Mac (#57), the Mac's sounds (#75), and the link's own switch,
      updates and Quit (#78).
- [ ] TestFlight only, or the App Store.
- [ ] Whether a Mac client is wanted at all.
