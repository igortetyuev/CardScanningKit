# CardScanningKit — card-parsing harness & regression suite

Compiles the library's parsing sources on macOS so real card photos can
be debugged and regression-tested in seconds — no simulator, no Xcode UI.
Vision OCR and **Apple Intelligence** (FoundationModels) both run natively on
the Mac, so the full `parseWithIntelligence` pipeline behaves as it does on
device: OCR lines → AI line hints → heuristic parse → AI gap fill → two-side
merge.

## Usage

```bash
cd businesscard

# Parse one or more photos exactly like the app's scan batch.
# Consecutive pages auto-merge (two-sided cards), same as in the app.
swift run parse-card ~/Downloads/cardtests/1_2.jpg ~/Downloads/cardtests/1.jpg

# Non-English card:
swift run parse-card --language de card.jpg

# Heuristics only — the pipeline a device without Apple Intelligence runs:
swift run parse-card --no-ai card.jpg

# Regression tests over the fixture photos. Requires Apple Intelligence;
# regeneration refuses to overwrite the baseline when the model is unavailable.
swift test

# Just re-parse every fixture and rewrite fixtures-baseline.json:
swift test --filter regenerateFixtureBaseline

# On a machine with Apple Intelligence switched off, run the deterministic
# subset without the model-dependent checks or baseline regeneration:
swift test --skip 'regenerateFixtureBaseline|appleIntelligenceIsAvailable|stackedNameBeatsAServiceLineShapedLikeOne|nuruZiyaIsPersonLessWithTheRealStreetAddress'
```

The CLI report shows, per side: every OCR line with its box height, the Apple
Intelligence hint for that line (`<personName>`, `<address>`, `<slogan>`), the
parsed fields, then the merged result. If hints print as UNAVAILABLE, Apple
Intelligence is off, still downloading, or unsupported for that language — the
parse then runs heuristics-only, exactly as the app would.

## How the library sources are organized

This is an autonomous copy, not a symlinked harness over the original Roliq
workspace. The production parsing code lives in `Sources/CardScanningKit/`:

| File | Role |
|---|---|
| `Services/CardParser.swift` | heuristic claim-and-score parser |
| `Services/CardTerms.swift` | per-language keyword/tuning tables |
| `Services/CardIntelligence.swift` | Apple Intelligence hints + gap fill |
| `Services/CardSideMerger.swift` | two-sided card merge rules |
| `Services/CardOCR.swift` | iOS Vision OCR, rotation, normalization |
| `Services/BusinessCardScanner.swift` | public end-to-end scan pipeline |
| `Services/CardTranslator.swift` | transliteration/translation support |
| `Models/CardLanguage.swift` | language model / Vision candidates |
| `Models/ParsedCardDraft.swift` | the draft the merger operates on |
| `Models/ScannedCard.swift` | library-owned platform-neutral card value |

`Sources/CardScanningKit/Harness/MacCardOCR.swift` is the macOS OCR shim used
only by the CLI and regression suite: the iOS `CardOCR.swift` imports UIKit and
cannot compile on macOS. The shim mirrors its recognition settings (accurate
level, language/correction resolution, top-candidate text + bounding-box
heights). If `CardOCR.recognitionSetup` changes, update the mirror.

`Package.swift` uses the same semantic settings as the original app targets
(`SWIFT_VERSION = 5.0`, `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`).

## Requirements

- macOS 26+ on Apple silicon, Xcode 26 toolchain.
- Apple Intelligence enabled in System Settings (model downloaded). The
  `appleIntelligenceIsAvailable` test fails loudly when it isn't, so a
  heuristics-only run is never mistaken for the real pipeline.

## Fixture baseline (`Tests/CardScanningKitTests/fixtures-baseline.json`)

`FixtureBaselineTests.regenerateFixtureBaseline` runs the full pipeline over
every photo in `Fixtures/` and rewrites the baseline JSON: per card, every
OCR line with its box height and Apple Intelligence hint, the parsed fields
per side, and the merged result. Fixture naming drives the grouping —
`1.jpg` + `1_2.jpg` are two sides of card "1" and go through the pipeline as
one scan batch (so two-sided cards auto-merge); a lone `2.jpg` is a one-photo
card.

Cards `36`–`65` were cut out of five photographs of a card holder's pages
(six cards to a page), so they are a single unsorted batch of whatever a real
wallet holds — logo lockups, licence numbers, two people on one phone line,
credentials, vertical cards — rather than a set picked to exercise anything.

Each card also carries a **`heuristicsOnly`** block: the same photos parsed
with Apple Intelligence skipped entirely. Both pipelines ship — the model is
off, still downloading, or unsupported for the card's language on plenty of
devices — so both are recorded and both are pinned
(`RealPhotoTests.heuristicsOnlyPipelineHoldsTheEssentials`). When a fix
depends on a model hint, check the no-model column too: the deterministic
path usually needs its own rule.

The file is committed on purpose: after a parser change, rerun the filter
above and `git diff` the JSON to see exactly which cards and fields moved —
that diff is the regression review. The test fails loudly if OCR reads
nothing from a photo or Apple Intelligence is unavailable (a heuristics-only
baseline would be misleading).

## Adding a regression card

1. Drop the photo(s) in `Tests/CardScanningKitTests/Fixtures/` — either the
   `N.jpg`/`N_2.jpg` convention or a descriptive `<person>-<side>.jpg` name
   (any `base`/`base_2` pair groups as one card).
2. Rerun `swift test --filter regenerateFixtureBaseline` and commit the
   baseline diff — that snapshot is the regression record.
3. For decisions that must never regress, add a test in
   `RealPhotoTests.swift`. Pin **decisions**, not exact strings: OCR and
   model output drift across macOS versions, so assert things like "this
   label never lands in a field", "these two pages merge", "the email's
   local part survives" — and use `withKnownIssue(isIntermittent: true)` for
   behavior that's wrong today but not yet fixed.

## Issues the card-holder batch exposed (2026-09-07) — all fixed

Cards `36`–`65`, added as one unsorted batch. Each is pinned by a test in
`RealPhotoTests.swift`; the fixture that produced it is named.

- **Area code dropped with the opening bracket** (`44`): OCR read "(908)
  752-8574" as "908) 752-8574" on two of three numbers, and NSDataDetector
  started at the ")" — storing "7528574", a wrong number rather than a
  missing one. The bracket is restored before detection, and only on a line
  whose brackets genuinely don't balance.
- **Licence numbers stored as phones** (`49`): "NY LIC#: 1600116990" is ten
  digits, which is exactly what the detector is looking for. The label is the
  only thing that separates the two, so licence labels join the tax-id labels
  that were already skipped.
- **A person invented from a phone line** (`54`): "Csaba 732-648-6555 Carlos
  443-570-1202" names who to call on each number; the residue the phone pass
  left read as one person, "Csaba Carlos". With a person claimed, the trade
  line kept the job title too — so the retraction rule that hands a
  person-less card's title back to the company scorer never ran, and the card
  had no company. A line printing two numbers now donates no name.
- **A labelled role kept its label and lost the person** (`61`): a card that
  lists its people role-first ("President: Jasmine Burgos") stored the whole
  line as the title, and the name pass then took the only other two
  capitalized words on the card — off the materials list ("Modified
  Bitumen"). The mirror of the comma form (`nameTitleSplit`) now splits it.
- **Credential kept in the surname, again** (`43`): "Anthony Mandile CFP®".
  The unpunctuated-suffix rule added for "DDS" strips dots before looking the
  token up, and a card sets its credential with the mark it was awarded
  under. The lookup folds to letters now.
- **A stacked role read as a place** (`43`): "Associate Vice President" /
  "Wealth Manager" / "Partner" sets its last line flush against the address
  block in the same body font, and the title-case orphan pass took it —
  leaving the address opening on "Partner, 2 Grand Central Tower". A line
  naming a role is not a place, the way a line naming the trade already
  wasn't.
- **Half a brand from a logo lockup** (`51`, `63`): "SENIOR" over a
  display-size "Helpers", "NiMBLE" over "moving solutions". The same-font
  block scan is what stops a company from swallowing the body text under it
  and can't simply be relaxed — but the domain settles what the sizes cannot:
  when the claimed line spells only part of the brand and the line touching
  it spells the rest, the two are one name.
- **A role line beat the logo to the company** (`44`): "Mortgage Loan
  Originator" shares "loan" with loandepot.com and carries a corp keyword;
  "loanDepot" spells the whole domain and carried neither. Spelling the whole
  brand now scores. The run-together handle a card prints as a URL spells it
  too, and is excluded the way the block bonus excludes it — a logo is
  typeset, the handle is one unbroken lowercase token.
- **A disclosure line as the company** (`47`): "An Independent Agent
  Representing Aflac" names the brand without being it. A company name never
  opens on a pronoun, for the same reason a job title doesn't — except on
  "The", which brands open on all the time (`8`, `9`, `36`).
- **A tagline as the job title** (`65`): with no title printed, `fillGaps`
  answered with "Technology Strategies for Business Growth" — grounded in the
  card, and not any field already claimed. `isSloganLike` is the wrong test
  (a real title built around a preposition reads as a sentence by it); what
  separates the two is the role word.
- **A trade word left under the brand** (`65`): `brandPrefix` folds a
  brand-over-trade lockup together when the trade word is what scored
  ("LUMEN" over "DENTAL"). The same lockup scores from the other end when the
  brand itself spells the domain ("(e) mazzanti." over "technologies"), and
  there nothing reached back down — a trade word is set deliberately smaller
  than the logo above it, which is what the same-font gate exists to notice.
  Left off the card the word is not merely lost: it is then the most
  prominent unclaimed line, so `fillGaps` offered it as the job title.
- **A middle initial in the surname** (`41`, `46`): "Michael E. Cattani"
  stored "E. Cattani", which is what then reaches Contacts, the vCard, and
  every cross-side name match.
- **A misspelt role from the model** (`41`): the model answers a card
  printing "ATTORNEYS AT LAW" with "Attornye" on some runs and "Attorney" on
  others. `snappedTitle` was built for exactly this but held to a stricter
  slop than `grounded` had already allowed the answer through on.

### Known, not fixed

- `60` (Kappock): a vertical card whose tiny display type OCRs "ESQ." as
  "ESO.". The name line is claimed as the company and no person is read. The
  fix would have to turn on that one misread glyph.
- `57` (Menares): a personal-brand domain
  (alexandermenaresbuilder.com) makes the person's own name the strongest
  company candidate, and the domain penalty in the name scorer then rules the
  person out. The card stores a company and no person.
- `53` (Comstock): the card names both owners on one line ("NATHAN &
  ALYSSA"), which the name pass skips outright — "&" marks a brand line — so
  the role line under it ("OWNERS & DESIGN-BUILD TEAM") takes the company
  slot. Two people in one field is a data-model question, not a parser one.

## Issues this harness exposed (2026-08-24) — all fixed

Each is pinned by a test; the fixture that produced it is named.

- **Hallucinated address** (`1`): `fillGaps` returned an address assembled
  from words genuinely on the card — the person's name, or the card's own
  email — which the token-level `grounded` check could not reject. The fake
  address made `CardSideMerger.hasContactInfo` true for both faces, blocking
  the auto-merge. Fixed by `CardIntelligence.plausibleAddress`: an address
  always carries a digit, never an "@", and never merely replays the name.
- **Digit-less lines claimed as addresses** (`4`, `5`, `6_2`): the model
  labels display slogans ("LIFE IS LITE"), taglines and colleagues' names as
  addresses. A hint-marked line now needs a digit, and must match the font
  size of a line the address patterns recognized.
- **Person-less cards inventing a person** (`4`, `5`): a one-word logo took
  the name slot (the email-local bonus handed "MOTARY" the card), and a
  display slogan read as a three-word name without a hint. Names now need two
  words, and a line carrying a sentence word is a phrase, not a person.
- **Company under-read** (`1`, `4`): a trade line the model calls a slogan
  ("WITCH FOR HIRE") left the card with no company; and a two-line brand
  ("NURU" over "ZIYA") lost to the big logo repeat above it. Company
  candidates are now scored as whole blocks, by how much of the website
  domain they spell.
- **Fax and third numbers dropped** (`6`): the parser skipped fax lines
  outright and had exactly two slots. Numbers are now a list (`CardPhone`),
  each with its kind, end to end — parse, storage, review/detail UI, vCard
  and Contacts.
- **Trade line as a job title** (`5`): "MOBILE NOTARY SERVICE" and the
  tagline "Navigating Notary Needs" both carry the title keyword "notary"
  and no corp keyword, so whichever one Apple Intelligence left unhinted
  claimed the job title on a card with nobody on it — the heuristics-only
  path took the trade line every time. A title needs a person: with no name
  claimed, the title is retracted and the line handed back to the company
  scorer, the same rule `CardIntelligence.fillGaps` already applied.
- **Trade word alone as the company** (`11`): a logo lockup sets the brand
  large over its trade in smaller caps ("LUMEN" over "DENTAL"). The keyword
  bonus handed the company slot to "DENTAL", and the block scan only walks
  downward through same-size lines, so the brand was dropped. A bare trade
  word now folds in the display line above it. Two designs carry the same
  lockup (`11`, `12`); the second prints the dentist under it.
- **Credential kept in the surname** (`12`): "Nima Raoufinia DDS" stored a
  last name of "Raoufinia DDS". The comma form (", MD") was already cut;
  `cleanNameLine` now drops the unpunctuated suffix too, stopping at a
  two-token name so a surname is never mistaken for a credential. Once the
  name lets go of it, `fillGaps` reads the loose "DDS" as the role it was
  looking for, so a credential-only title is refused there as well.
- **Label leftovers as content** (`6`, via pasted text): claiming the number
  out of "Phone (Main): 703-687-3601" left "Phone (Main)" behind, which the
  company scorer absorbed as a subtitle.
