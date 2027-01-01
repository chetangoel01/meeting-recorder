// How loud something is, from 0 to 1, for a picture of it.
enum SoundLevel {
    // Quiet rooms are around -50 dB, and speech close by reaches -15.
    static func fraction(ofDecibels power: Float) -> Float {
        min(max((power + 50) / 40, 0), 1)
    }
}
