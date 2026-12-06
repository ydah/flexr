# Compare lexers in a pull request

The action reads static Flexr specifications from the base commit and the
working tree. Each changed selection appears in the GitHub job summary with
its shortest witness and rule lines. `changed` is true for added, removed,
or behaviorally different specifications. An inconclusive comparison fails
the step and leaves its diagnostic in the summary.

Install Ruby 3.4 or later before running the action. Pin the action to a
reviewed commit from the Flexr repository. The action uses its own Flexr
source and needs no installation step in the consumer project.

```yaml
name: Lexer comparison
on: pull_request
permissions:
  contents: read
jobs:
  compare:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1
        with:
          fetch-depth: 0
          persist-credentials: false
      - uses: ruby/setup-ruby@be3c7df29b3349ec6bcfc6b4792f1cf9f5237d18
        with:
          ruby-version: '4.0'
      - uses: ydah/flexr/actions/lexer-diff@REVIEWED_COMMIT_SHA
        with:
          specs: lib/**/*.flexr.rb
          base: ${{ github.event.pull_request.base.sha }}
```

To post a link to the witnesses, use a second workflow on the default
branch. It takes the run ID and pull request number from GitHub's event
and needs no checkout. GitHub can omit the associated pull request from a
`workflow_run` event. The condition skips the comment in that case.

```yaml
name: Link lexer report
on:
  workflow_run:
    workflows: [Lexer comparison]
    types: [completed]
permissions:
  pull-requests: write
jobs:
  link:
    if: github.event.workflow_run.event == 'pull_request' && github.event.workflow_run.pull_requests[0].number
    runs-on: ubuntu-latest
    steps:
      - env:
          GH_TOKEN: ${{ github.token }}
          GH_REPO: ${{ github.repository }}
          PR: ${{ github.event.workflow_run.pull_requests[0].number }}
          RUN: ${{ github.event.workflow_run.id }}
        run: gh pr comment "$PR" --body "Lexer comparison and witnesses — $GITHUB_SERVER_URL/$GITHUB_REPOSITORY/actions/runs/$RUN"
```
