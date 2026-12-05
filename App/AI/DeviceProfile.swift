import Foundation
import os

/// Memory-dependent settings for on-device models.
///
/// iPhones with 6 GB (iPhone 14 Pro, 15, 15 Plus) can run a 4-bit 4B model with the
/// increased-memory-limit entitlement, but only with a shorter context and a small GPU cache.
struct DeviceProfile: Equatable, Sendable {
    enum Tier: String, Sendable { case small, medium, large }

    let tier: Tier
    /// Upper bound for the model's KV cache, in tokens.
    let maxKVSize: Int
    /// Prompt budget for `ContextBuilder`, in characters (≈ 4 per token).
    let contextBudgetChars: Int
    /// Max characters per file included in the prompt.
    let maxFileChars: Int
    /// MLX GPU buffer cache limit, in bytes.
    let gpuCacheLimitBytes: Int

    /// `physicalMemory` reports a little less than the marketing size (≈ 5.6 for 6 GB).
    static func forMemory(gb: Double) -> DeviceProfile {
        if gb >= 7.0 {
            return DeviceProfile(tier: .large, maxKVSize: 16_384, contextBudgetChars: 24_000,
                                 maxFileChars: 12_000, gpuCacheLimitBytes: 256 << 20)
        } else if gb >= 5.0 {
            return DeviceProfile(tier: .medium, maxKVSize: 6_144, contextBudgetChars: 14_000,
                                 maxFileChars: 8_000, gpuCacheLimitBytes: 32 << 20)
        } else {
            return DeviceProfile(tier: .small, maxKVSize: 3_072, contextBudgetChars: 8_000,
                                 maxFileChars: 5_000, gpuCacheLimitBytes: 16 << 20)
        }
    }

    static let current = forMemory(gb: Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824)

    /// Memory the app may still allocate before iOS terminates it (0 in the simulator / unknown).
    static var availableMemoryBytes: Int {
        #if os(iOS) && !targetEnvironment(simulator)
        return Int(os_proc_available_memory())
        #else
        return 0
        #endif
    }

    /// The catalog model to suggest for this device.
    func recommendedRepo(in entries: [ModelCatalog.Entry], memoryGB: Double) -> String? {
        entries.filter { $0.minMemoryGB > 0 && $0.minMemoryGB <= memoryGB + 0.5 }
            .max { $0.approxSizeGB < $1.approxSizeGB }?.repo
    }
}

extension ContextBuilder {
    /// A context builder sized for this device.
    static var forCurrentDevice: ContextBuilder {
        var builder = ContextBuilder()
        builder.budgetChars = DeviceProfile.current.contextBudgetChars
        builder.maxFileChars = DeviceProfile.current.maxFileChars
        return builder
    }
}
