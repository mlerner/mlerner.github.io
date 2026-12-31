---
layout: post
title: "Getting back to writing"
categories:
---

You may not have noticed that I stopped writing for a while. Part of that was life: we had a kid, which is great, I would recommend. Admittedly, I also became disenchanted with the process I was running - AI has only been getting better at writing, leading me to introspect on the point of what I was doing and how I could continue to deliver something that was useful to others.

After mulling it over, I've landed on trying to get back to it. Writing is still how I learn, and numerous people have reached out since I last published to thank me after finding blogs valuable - thank you to everyone who did that.

I want to keep spreading that knowledge. Even on a longer horizon where AI can do more, I'd still write because learning remains my north star - at the end of the day, I find reading and writing about academic computer science to be fun!

It's also an incredibly exciting time for systems and computer science. AI is pushing the field in new directions. Squeezing performance out of systems matters even more now{% sidenote 'dualpath' "[DualPath](https://dl.acm.org/doi/pdf/10.1145/3789240.3829159) (SIGCOMM 2026) is a good example: for multi-turn agentic inference, the bottleneck has moved from computation to loading the KV-cache from storage." %}. Designing capabilities that agents can use is also impactful{% sidenote 'yolofs' "[YoloFS](https://yolofs.github.io/) (SOSP 2026) starts from the fact that coding agents regularly corrupt, lose and leak files, and builds a filesystem that stages changes, snapshots them and asks before sensitive accesses." %}.

AI is also invigorating whole fields of research, specifically around security{% sidenote 'fields' "In security, [Contextual Agent Security](https://arxiv.org/abs/2501.17070) (HotOS ’25) proposes generating security policies just in time, for the context an agent is acting in. In specification and formal methods, [SYSSPEC](https://www.usenix.org/conference/fast26/presentation/liu-qingyuan) (FAST ’26, Best Paper) generates a file system from a precise specification in place of an ambiguous prompt." %}.

That brings me to how I plan to use AI to learn and share with others - I don't want to publish slop. I intend to use AI to help me with the tedious bits around my process: finding papers from new conferences, proofreading, checking that I haven't skipped over technical details, making sure links point to the right place, and formatting.

My primary goal is producing content that allows me to learn, and for others to learn alongside me. The ideas and the notes are mine, but I'll use AI to turn my notes into a first draft, and it can act as an editor that rephrases what was unclear. My friends often did that for me, but they're busy. Top of mind for me are the guidelines in [There are no lossless transformations of natural language text](https://sophiebits.com/2026/06/25/there-are-no-lossless-transformations-of-natural-language-text) published by Sophie Alpert. Her first principle is the one I'll hold myself to: I review every sentence before it goes out, and I stand behind each one.

As for what's next, I'm going to aim to publish more frequently, maybe weekly. I also want to explore different ways of making content: shorter posts paired with software that lets you go deeper on a paper on your own, conference roundups, and videos of the papers. Watch this space 🙂
