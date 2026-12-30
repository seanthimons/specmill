# First-time package author walkthrough

Use this task for #375 and repeat it for #385. Give the participant this sheet,
the frozen local schema files, a fresh directory and the installed tools. Keep
the benchmark script, completed client and prior results out of view. Record
versions and any dependency installation separately.

## Task

You are making a new R package from a local API description. Use the published
getting-started guide for the installed version and any other public specmill
documentation you find useful. For the unaided trial, work without coaching,
code completion that writes the solution or an existing client. Record any
help you need. You can stop at a blocker.

1. Use either the prompted or scripted setup. Choose a new package name,
   example author details and a license. Keep all operations selected. Skip
   optional live probes and lifecycle customization.
2. Generate the wrappers and check that the output is current.
3. Without sending a request, verify the prepared GET method and URL for
   the assigned example below. Do not supply real credentials or register
   an account.
4. Leave a repeatable test in the package that calls this wrapper and checks
   its request. Run the test and show the passing result.

| Input | Expected request |
|---|---|
| Catalogue, item `item-1` in English | `GET https://api.example.org/items/item-1?language=en` |
| EPA AQS, public availability | `GET https://aqs.epa.gov/data/api/serviceAvailable` |

## Observation sheet

Record one row per event, including unsuccessful attempts. Log each decision
in the author's own words, the file or command involved, and how the author
found the answer. Omit personal information, credentials and request dumps.

| Elapsed | Active work | Waiting | Event or error | Guide section | Decision or edit |
|---|---|---|---|---|---|
| | | | Start with local schema and empty destination | | |
| | | | First wrapper written | | |
| | | | First correct offline request | | |
| | | | First passing package test | | |

Count prompts, retries, documentation lookups and files edited by hand.
Separate schema fixes, optional customization, tool setup and test authoring.
Count distinct decisions separately from the number of times each is applied.
Ask what felt repetitive and which steps the author expected to perform in
configuration or in R.

Use fresh participants for first attempts when possible. Mark repeated tasks,
prior experience, interruptions and any assistance. If comparing with manual
scaffolding, give both paths the same endpoints, deliverables and checks.
Keep a one-wrapper exercise separate from full package parity.
