# Create Readable Code Style Guidelines

Source: <t3-thread://v2/a4a139d6-72c7-45b5-b114-b352c982d947/30a5a7a3-2871-4905-9299-bf7a0666fda8>

Conversation date: 2026-10-29 (UTC). This is a historical Q&A record.
Questions are reproduced with minor whitespace cleanup; large diagnostic pastes are
summarized where noted. Answers are the last assistant reply before the next
request; intermediate progress updates are omitted. Commands and completion claims
reflect that point in the conversation, not a fresh verification.

Read the [current guides](../README.md) before using historical commands.
In particular, database logins now use `NAME_user`, PHP requires a version and
uses `--require-all` for strict checking, and NGINX/MySQL use vendor repositories.
Older claims about repository remotes, privacy, packages and test results describe
what was reported then. Attachments are referenced, not copied; credential-bearing
attachment contents are excluded.

## 1. Question or request

Need to write some code writing guidelines broski. I don't like that you wrote everything next to each other. Code should be able to breath. And the reader should not have to struggle to read it either.

### Answer received

You can add this to `AGENTS.md`:

```markdown
## Code readability

Write code that is easy to scan and comfortable to read. Give it room to breathe.

- Separate logical steps with blank lines: preparation, validation, execution, and returning a result.
- Keep related statements together. Avoid both walls of code and blank lines between every statement.
- Put one statement on each line. Avoid compressing several actions into a single expression.
- Split long argument lists, conditions, arrays, and method chains across lines when it makes them easier to follow.
- Prefer straightforward control flow. Use early returns to reduce nesting where helpful.
- Give variables and functions clear names that explain their purpose.
- Extract complicated expressions into named intermediate values when those names clarify the logic.
- Keep functions focused, but avoid splitting simple logic into tiny helpers that force readers to jump around.
- Use comments to explain intent, constraints, or surprising decisions. Do not narrate obvious code.
- Follow the project's formatter and language conventions. Within those constraints, favor readability over compactness.

Before finishing, read the code as someone encountering it for the first time. Its structure and intent should be clear without mentally unpacking dense expressions.
```

## 2. Question or request

how about you write that in?

### Answer received

Added the guidelines to [AGENTS.md](../../AGENTS.md).
