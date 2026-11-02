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

## Documentation examples

Use neutral example values in documentation, archived Q&A and test comments.
Use reserved domains such as `example.com`, generic accounts such as `admin`
and repository owners such as `example-org`. Do not record personal hostnames,
usernames or deployment-specific identifiers in the repository.

## Deploying script changes

Maintain production script changes in this repository. Commit and push the changes,
then pull the committed version into the server's checkout before running the new
code. Do not deploy by copying modified scripts into the server checkout or leave
uncommitted script changes there. Keep generated service configuration and backups
outside the checkout.

## Git SSH authentication

Use the repository owner's standard `~/.ssh/config` to select deployment keys.
Preserve existing SSH entries. Do not configure checkout-local `core.sshCommand`
overrides to bypass the user's SSH configuration. Isolated site users can each
use a `Host github.com` entry for their own key; multiple keys for the same host
under one Linux user require host aliases.
