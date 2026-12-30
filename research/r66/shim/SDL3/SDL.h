#pragma once
#include <cstdint>
#define SDL_LIL_ENDIAN 1234
#define SDL_BIG_ENDIAN 4321
#define SDL_BYTEORDER SDL_LIL_ENDIAN
struct SDL_Texture; struct SDL_Renderer; struct SDL_Rect; struct SDL_FRect {float x,y,w,h;};
using SDL_PixelFormat=uint32_t;
constexpr SDL_PixelFormat SDL_PIXELFORMAT_UNKNOWN=0, SDL_PIXELFORMAT_ABGR8888=1, SDL_PIXELFORMAT_RGBA8888=2, SDL_PIXELFORMAT_BGRA8888=3;
constexpr int SDL_TEXTUREACCESS_STATIC=0,SDL_TEXTUREACCESS_STREAMING=1,SDL_BLENDMODE_NONE=0;
inline SDL_Texture* SDL_CreateTexture(SDL_Renderer*,SDL_PixelFormat,int,int,int){return nullptr;}
inline void SDL_DestroyTexture(SDL_Texture*){}
inline bool SDL_SetTextureBlendMode(SDL_Texture*,int){return false;}
inline bool SDL_LockTexture(SDL_Texture*,const SDL_Rect*,void**,int*){return false;}
inline void SDL_UnlockTexture(SDL_Texture*){}
inline bool SDL_UpdateTexture(SDL_Texture*,const SDL_Rect*,const void*,int){return false;}
inline const char* SDL_GetError(){return "headless";}
