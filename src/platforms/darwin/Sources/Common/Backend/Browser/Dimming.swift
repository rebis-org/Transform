public enum Dimming {
    public static func iconOpacity(dimming: Double) -> Double {
        min(max(dimming - 0.2, 0), 1)
    }
}
