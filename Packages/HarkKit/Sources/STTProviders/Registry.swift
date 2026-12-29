import STTCore

/// Every provider, in the order they're listed.
public enum Providers {
    public static let all: [any STTProvider] = [
        Apple(),
        Deepgram(), AssemblyAI(), Speechmatics(), Soniox(), ElevenLabs(), Gladia(), RevAI(),
        XAI(), Mistral(), Cartesia(), Inworld(), Meta(), Alibaba(), OpenAI(),
        OpenRouter(), Gemini(), GoogleCloud(), Azure(),
    ] + OpenAICompatible.all

    public static func find(_ id: String) -> (any STTProvider)? { all.first { $0.id == id } }
}
