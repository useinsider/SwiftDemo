---
name: start
description: Insider iOS SDK assistant entry point. Use when the user wants help with the Insider iOS SDK in an Xcode project and has not said whether they want a new integration or an audit — for example "help me with Insider on iOS" or "/insider-ios:start". Asks which one and hands over to the setup or audit skill.
---

# Insider iOS SDK Assistant

Reply in the user's language. Keep code, file names, Xcode menu paths and PASS/WARN/FAIL labels in English.

Ask this and nothing else — do not run tools or read files first:

> **Insider iOS SDK Assistant**
>
> What would you like to do?
>
> **1.** Set up a new Insider integration in an Xcode project
> **2.** Audit an existing integration (for example, push or rich push images not working)
>
> Type **1** or **2**.

- **1** → invoke the `insider-ios:setup` skill and follow it.
- **2** → invoke the `insider-ios:audit` skill and follow it.
- Anything else → ask again: "Please type **1** to set up a new integration or **2** to audit an existing one."

If the user already said what they want ("audit my project", "set up Insider"), skip the question and invoke the matching skill directly.
