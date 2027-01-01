# AI analysis

You ask a question, such as "Why did this game contact a server every 15 minutes?". A model looks for the answer in a set of records you chose.

Turn it on first: set `COMPOSE_PROFILES=ai` in `.env` and run `docker compose up -d`.

## Models

| Provider | Where your data goes |
|---|---|
| Ollama | Stays on your network |
| Claude, OpenAI, Gemini | The chosen records go to that company. Needs your own API key |

Keys stay on the server. Only the AI worker can decrypt them, and the phone never gets them. Set a spending limit per run and per month. For a cloud model whose price the server doesn't know, a run ends after 400,000 tokens.

## A run

1. Choose the source: a capture, an app, a collection or a time span.
2. The server copies those records into a fixed set of up to 5,000 and cleans it again.
3. Search that set yourself. It is everything the model can see. Cleaning can miss a secret under an unusual name, so look before a cloud run.
4. Start the run. A cloud run asks for your passkey first.

The model can count, list and open records in the set, and suggest findings. It has no internet access and can't reach the phone. Every lookup is logged, so you can follow how it got to its answer.

## Suggested findings

Each suggestion must quote at least one record. The server compares the quote with that record and rejects the suggestion if the text isn't there. It stays a suggestion until you keep it.

A matching quote proves that the text exists. Whether the conclusion is right is still yours to judge.

!!! note "Traffic can lie"

    A server could hide instructions for the model in its answers. Records are passed as data, and the model is told to report such attempts.
