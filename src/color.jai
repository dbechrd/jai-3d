// Enabling this makes gradients look weird.. hmm.
SRGB :: false;

srgb :: (color: Vector4) -> Vector4 {
    #if SRGB {
        return srgb_to_linear(color);
    } else {
        return color;
    }
}

PURPLE         :: Vector4.{ 0.5, 0.2, 0.8, 1.0 };
SKY_BLUE       :: Vector4.{ 0.5, 0.7, 1.0, 1.0 };
WATER_BLUE     :: Vector4.{ 0.2, 0.4, 0.7, 1.0 };
BEACH_BROWN    :: Vector4.{ 0.7, 0.6, 0.3, 1.0 };
GRASS_GREEN    :: Vector4.{ 0.2, 0.4, 0.0, 1.0 };
LOW_ROCK_GRAY  :: Vector4.{ 0.5, 0.4, 0.3, 1.0 };
HIGH_ROCK_GRAY :: Vector4.{ 0.6, 0.6, 0.6, 1.0 };
SNOW_WHITE     :: Vector4.{ 0.9, 0.9, 1.0, 1.0 };

PURPLE_LINEAR         :: #run srgb(PURPLE);
SKY_BLUE_LINEAR       :: #run srgb(SKY_BLUE);
WATER_BLUE_LINEAR     :: #run srgb(WATER_BLUE);
BEACH_BROWN_LINEAR    :: #run srgb(BEACH_BROWN);
GRASS_GREEN_LINEAR    :: #run srgb(GRASS_GREEN);
LOW_ROCK_GRAY_LINEAR  :: #run srgb(LOW_ROCK_GRAY);
HIGH_ROCK_GRAY_LINEAR :: #run srgb(HIGH_ROCK_GRAY);
SNOW_WHITE_LINEAR     :: #run srgb(SNOW_WHITE);