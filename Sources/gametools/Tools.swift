import GTCore
import ClothModule
import FaceModule
import HapticModule
import LightModule
import LinkModule
import MaterialModule
import MotionModule
import SkinModule
import TerrainModule
import TextureModule
import VoxelModule

/// What the command line and the app both offer. This file is compiled into both, so they can't differ.
enum Tools {
    static let registry = CommandRegistry(modules: [
        ProjectModule.self,
        MaterialModule.self,
        TextureModule.self,
        HapticModule.self,
        TerrainModule.self,
        LightModule.self,
        SkinModule.self,
        VoxelModule.self,
        MotionModule.self,
        FaceModule.self,
        ClothModule.self,
        LinkModule.self,
    ])

    /// Text fields that speak of files but take one plain name. Each module refuses "/" and a leading dot in them.
    static let plainText: Set<String> = [
        "material.import.name", "material.export.profile", "texture.decode.profile",
        "haptic.render.profile", "haptic.render.name", "haptic.export.profile", "haptic.export.name",
        "terrain.export.profile", "terrain.export.name",
        "light.export.profile", "light.export.name",
        "skin.export.profile", "skin.export.name", "voxel.export.profile", "voxel.export.name",
        "motion.export.profile", "motion.export.name", "face.export.profile", "face.export.name",
        "cloth.export.profile", "cloth.export.name",
    ]
}
