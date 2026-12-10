---
title: Studio: a team of agents
icon: person.3.sequence
keywords: studio team agents agent director designer programmer graphics tester reviewer c64 commodore game parallel second model review quality
---
In the **Studio** a team of agents makes a project together, for example a Commodore 64 game. Each agent is a conversation of its own, and several work at the same time.

## The team
- The **director** (regisseur) divides the work and guards the quality. It does not write code itself.
- The **designer** (ontwerper) writes DESIGN.md: the game, the memory map, the files and a list of checks for "done".
- The **programmer** (programmeur) writes the 6502 code and builds until there are no errors.
- **Graphics & SID** makes sprites, character sets, pictures (with the image model FLUX) and music.
- The **tester** plays the game in VICE and writes PASS or FAIL per check in TESTREPORT.md.
- The **reviewer** reads the code for real mistakes and writes REVIEW.md.

It is done only when the tester gives every check PASS and the reviewer finds no more mistakes. The director commits every round that builds with git.

## Two models
The team runs on the model you chose; the engine then writes for several agents at once. Under **Ontwerp en review** you choose a second model that fits beside it. It runs on an engine of its own and makes other mistakes than the team, which is what a review needs.

Measured on an M4 Max with 128 GB: four agents on one Qwen4 write 146-162 tokens per second together, about 40 each. Two copies of the same model do not help; two different models side by side do.

## Starting a project
1. Choose **Studio** in the sidebar.
2. Choose a folder (the project goes there) and describe what the team makes.
3. Choose the second model and how many agents may work at once.
4. Click **Start de studio**.

With **Agents werken zonder te vragen in de projectmap** the team works on while you are away. What you forbid under Settings → Rights stays forbidden. Switched off, every agent asks you on a card.

Click the director or an agent to see its conversation. **Stop alles** stops the whole team; **Ga door** lets the director go on where it was.

To steer the team, write in `MACAIMAGIC.md` in the project folder: every agent reads it with its next step, also one that is already working. When an agent still works after 20 minutes, the director hears what it is doing. If it goes round in circles, the director stops it and gives a smaller task to a new agent.

## Changing the roles
Each role is a Markdown file in the Studio folder (button **Rollen…**). At the top: the name, the model (`team` or `review`) and the files the role may write; below that the instructions. Add a role of your own with a new file.
