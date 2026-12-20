#pragma once

#include <AudioToolbox/AudioToolbox.h>

#include <string>

bool bxAudioSessionAcquire(int32_t policy, std::string& error);
void bxAudioSessionRelease(int32_t policy);
void bxAudioSessionAttach(AudioComponentInstance unit);
void bxAudioSessionDetach(AudioComponentInstance unit);
