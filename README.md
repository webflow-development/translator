# Koe · local translation prototype

The iOS MAUI app bundles [Google TranslateGemma 4B](https://huggingface.co/google/translategemma-4b-it) as a text-only Q4_K_M GGUF (approximately 2.49 GB) and [llama.cpp](https://github.com/ggml-org/llama.cpp/tree/b8200) (MIT). The build verifies the model hash and bundles the Gemma Terms of Use and NOTICE. Before distributing the app, include the Gemma use restrictions in the terms governing distribution. Inference runs locally with Metal on supported iPhones and on the CPU in the simulator. Koe prepares the current typed draft after a short pause and reuses it on Send if the text, languages and reading setting still match. Only sent results appear in the chat.

Choose the two languages, select the speaker and type or dictate. Send translates and switches speakers. The model attempts to proofread the original separately. iOS produces optional romanization, using Japanese tokenization for Japanese text. Photo text goes through Apple Vision first. Check names, numbers, negation and readings against the original. A small model can make significant mistakes. Very long prompts or completions require splitting the message.

Chats and photos stay in the existing local store. Old AI messages remain readable. Reopening any chat selects translation mode. The app does not read old credentials or request new ones. Legacy authentication tests remain separate from the app. Apple speech recognition may need a network connection for some languages. Native speech playback uses installed voices.

## Build and verify

Use a Mac with Xcode, CMake, .NET 10 and the MAUI iOS workload. From the repository root run the following on Apple silicon.

    dotnet run --project tests/Koe.CoreChecks/Koe.CoreChecks.csproj -c Release
    bash scripts/prepare-local.sh iossimulator-arm64
    dotnet build Koe-Maui/Koe.csproj -f net10.0-ios -r iossimulator-arm64 -p:EnableCodeSigning=false

For a physical device use ios-arm64 in both places and configure signing. Repeat preparation after removing obj or changing architecture. Codemagic runs preparation in both workflows. Run the unsigned workflow on a test branch before publishing.

## Device acceptance checks

- Launch in airplane mode and translate “Ich habe keinen Fisch bestellt, nur zwei Tee.” Check the Japanese negation and quantity. Reply “注文を確認します。” and verify the speaker switch.
- Attach a Japanese menu with German selected as the speaker. Check OCR direction and compare results with a typed message in the same turn.
- Toggle readings and text size, select iPhone voices, pause and resume dictation and cancel generation. Verify that cancelling leaves no partial turn.
- Upgrade over an installation with saved chats, drafts and photos. Open a former AI conversation, translate, relaunch and confirm history and attachments survive.
- Measure cold start, time to first word, memory pressure and sustained performance on the oldest target phone. Check for termination after repeated photos and background transitions.

## Codemagic

**Koe iOS TestFlight** starts automatically on pushes to `main` when the app,
tests, build scripts, SDK configuration or `codemagic.yaml` change. A GitHub push
webhook must be connected to this Codemagic application. In Codemagic, open the
application's **Webhooks** tab to check recent deliveries or update the webhook.
If it is missing, configure a GitHub repository webhook with the Codemagic app's
payload URL (`https://api.codemagic.io/hooks/<appId>`) and the **Pushes** event.
The app ID is visible in the application's Codemagic URL. The existing Apple
integration and TestFlight publishing remain in use; no Codemagic API token is
needed for webhook-triggered builds.

The `changeset` filter watches `Koe-Maui/**`, `tests/**`, `scripts/**`,
`global.json` and `codemagic.yaml`. Documentation, store artwork and the legacy
Swift prototype do not require a full iOS build. Codemagic can initially queue a
build and skip it after fetching sources; its first build after enabling this
filter runs regardless of changed paths, and changes to `codemagic.yaml` always
qualify. The unsigned compile-check workflow remains manual. Existing running
builds are not configured to be automatically cancelled.
