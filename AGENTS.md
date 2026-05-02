# AGENTS.md

## Skill routing

When the user's request matches an available skill, invoke it via the Skill tool. The
skill has multi-step workflows, checklists, and quality gates that produce better
results than an ad-hoc answer. When in doubt, invoke the skill. A false positive is
cheaper than a false negative.

Key routing rules:
- Bugs, errors, "why is this broken", "this doesn't work" → invoke /investigate
- Test the project, find bugs, "does this work" → invoke /qa
- Code review, check the diff, "look at my changes" → invoke /review
- Ship, deploy, create a PR, "send it" → invoke /ship
- Architecture decisions, "does this design make sense" → invoke /plan-eng-review
- Product scope, "think bigger", "is this worth building" → invoke /plan-ceo-review
- Security audit, "is this secure" → invoke /cso
- Save progress, "save my work" → invoke /context-save
- Resume, restore, "where was I" → invoke /context-restore
- Upgrade gstack → invoke /gstack-upgrade
- Weekly retro, "how'd we do" → invoke /retro
- Code quality dashboard → invoke /health
