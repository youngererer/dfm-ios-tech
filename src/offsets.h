
#pragma once
#include <cstdint>

// ===== 字段偏移（DeltaForceClient 1.201.37117 UE4.27 定制版 SDK dump） =====
namespace off {
// UWorld
inline constexpr int kPersistentLevel    = 0x0F8;
inline constexpr int kOwningGameInstance = 0x190;
// ULevel
inline constexpr int kLevelActors        = 0x098;
// AActor
inline constexpr int kRootComponent      = 0x180;
// ACharacter
inline constexpr int kMesh               = 0x3D0;
// APlayerController
inline constexpr int kPawn               = 0x3F0; // AcknowledgedPawn
inline constexpr int kCtrlRot            = 0x3D8; // ControlRotation (FRotator)
inline constexpr int kCamMgr             = 0x408; // PlayerCameraManager
// APlayerCameraManager
inline constexpr int kCamCache           = 0x3E0; // FCameraCacheEntry
inline constexpr int kPov                = 0x10;  // FMinimalViewInfo inside cache entry
inline constexpr int kPovRot             = 0x10;  // FRotator inside FMinimalViewInfo
inline constexpr int kPovFOV             = 0x1C;  // float FOV inside FMinimalViewInfo
}

// ===== 功能开关与手感 =====
namespace cfg {
inline constexpr bool  kAimEnabled   = true;
inline constexpr bool  kEspEnabled   = true;
inline constexpr bool  kNoRecoil     = true;
inline constexpr float kAimFovPx     = 260.f; // 准星附近多少像素内才吸
inline constexpr float kAimSpeed     = 0.35f;
inline constexpr float kEspBoxScale  = 1.1f;
inline constexpr float kMaxDist      = 30000.f;
inline constexpr int   kMaxActors    = 4096;
inline constexpr float kReactMin     = 0.08f;
inline constexpr float kReactMax     = 0.16f;
inline constexpr float kJitterDeg    = 0.3f;
inline constexpr float kReleaseEvery = 45.f;
inline constexpr float kReleaseLen   = 0.5f;
}
