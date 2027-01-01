#pragma once

#include <stdint.h>

#include <algorithm>

static const double kBxSpeechGateLagLimit = 3.0;
static const double kBxSpeechGateLongestLead = 60;
static const double kBxSpeechGateLongestHang = 3600;
static const double kBxSpeechGateShortestWindow = 0.5;
static const double kBxSpeechGateLongestWindow = 15;
static const double kBxSpeechGateHopsInWindow = 10;
static const double kBxSpeechGateRounding = 1e-9;

struct BxSpeechGateSettings {
    double lead = 1.0;
    double hang = 3.5;
    double window = 0.75;
    double hop = 0.375;
    double onset = 0.40;
    double sureOnset = 0.60;
    double release = 0.30;
};

inline const char*
bxSpeechGateObjection(const BxSpeechGateSettings& settings) {
    if (!(settings.lead >= 0 && settings.lead <= kBxSpeechGateLongestLead)) {
        return "A speech gate's lead is from 0 to 60 seconds";
    }
    if (!(settings.hang >= 0 && settings.hang <= kBxSpeechGateLongestHang)) {
        return "A speech gate's hang is from 0 to 3600 seconds";
    }
    if (!(settings.window >= kBxSpeechGateShortestWindow && settings.window <= kBxSpeechGateLongestWindow)) {
        return "A speech gate's window is from 0.5 to 15 seconds";
    }
    double shortest = settings.window / kBxSpeechGateHopsInWindow - kBxSpeechGateRounding;
    if (!(settings.hop >= shortest && settings.hop <= settings.window + kBxSpeechGateRounding)) {
        return "A speech gate's hop is from a tenth of its window to the whole window";
    }
    return nullptr;
}

enum BxSpeechGateMove {
    kBxSpeechGateNone = 0,
    kBxSpeechGateOpen = 1,
    kBxSpeechGateClose = 2,
};

struct BxSpeechGateAction {
    BxSpeechGateMove move;
    int64_t frame;
    bool kept;
};

class BxSpeechGate {
public:
    BxSpeechGate(const BxSpeechGateSettings& settings, double rate)
        : onset(settings.onset),
          sureOnset(settings.sureOnset),
          release(settings.release),
          lead(frames(settings.lead, rate)),
          hang(frames(settings.hang, rate)),
          window(frames(settings.window, rate)),
          lagLimit(frames(kBxSpeechGateLagLimit, rate)) {}

    bool isOpen() const {
        return opened;
    }

    int64_t longestReach() const {
        return lead + 2 * window + lagLimit;
    }

    BxSpeechGateAction hear(int64_t start, int64_t end, double score) {
        bool follows = run >= 0;
        heard = std::max(heard, end);
        if (score >= onset) {
            if (!follows) {
                run = start;
            }
            if (follows || score >= sureOnset) {
                confirmed = true;
                spoken = end;
                return opened ? none() : open(run);
            }
        } else {
            run = -1;
        }
        if (opened && score >= release) {
            spoken = end;
        }
        return settle(end);
    }

    BxSpeechGateAction capture(int64_t frame) {
        return hold(late, frame - heard > window + lagLimit, true, frame);
    }

    BxSpeechGateAction keepOpen(bool held, int64_t frame) {
        return hold(kept, held, false, frame);
    }

    BxSpeechGateAction failOpen(bool held, int64_t frame) {
        return hold(failed, held, true, frame);
    }

    BxSpeechGateAction finish(int64_t frame) {
        bool worthKeeping = confirmed || kept;
        kept = false;
        late = false;
        failed = false;
        run = -1;
        heard = std::max(heard, frame);
        return opened ? close(frame, worthKeeping) : none();
    }

private:
    double onset;
    double sureOnset;
    double release;
    int64_t lead;
    int64_t hang;
    int64_t window;
    int64_t lagLimit;
    bool opened = false;
    bool confirmed = false;
    bool kept = false;
    bool late = false;
    bool failed = false;
    int64_t heard = 0;
    int64_t spoken = 0;
    int64_t run = -1;
    int64_t closed = 0;

    static int64_t frames(double seconds, double rate) {
        return static_cast<int64_t>(seconds * rate + 0.5);
    }

    static BxSpeechGateAction none() {
        return BxSpeechGateAction{kBxSpeechGateNone, 0, false};
    }

    BxSpeechGateAction open(int64_t frame) {
        opened = true;
        return BxSpeechGateAction{kBxSpeechGateOpen, std::max(closed, frame - lead), false};
    }

    BxSpeechGateAction close(int64_t frame, bool worthKeeping) {
        opened = false;
        confirmed = false;
        closed = frame;
        return BxSpeechGateAction{kBxSpeechGateClose, frame, worthKeeping};
    }

    BxSpeechGateAction settle(int64_t frame) {
        bool held = kept || late || failed;
        return opened && !held && frame - spoken >= hang ? close(frame, confirmed) : none();
    }

    BxSpeechGateAction hold(bool& flag, bool held, bool confirms, int64_t frame) {
        if (flag == held) {
            return none();
        }
        flag = held;
        if (!held) {
            spoken = std::max(spoken, frame);
            return none();
        }
        confirmed = confirmed || confirms;
        if (opened) {
            return none();
        }
        int64_t unheard = std::min(frame, heard);
        return open(run >= 0 ? std::min(run, unheard) : unheard);
    }
};
