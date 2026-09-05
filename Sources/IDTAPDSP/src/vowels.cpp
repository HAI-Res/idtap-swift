#include "vowels.h"

namespace idtap {

const double kVowelParams[kVowelRows][2][6] = {
    {{310, 2020, 2960, 45, 200, 400}, {290, 2070, 2960, 60, 200, 400}},
    {{400, 1800, 2570, 50, 100, 140}, {470, 1600, 2600, 50, 100, 140}},
    {{480, 1720, 2520, 70, 100, 200}, {330, 2020, 2600, 55, 100, 200}},
    {{530, 1680, 2500, 60,  90, 200}, {620, 1530, 2530, 60,  90, 200}},
    {{620, 1660, 2430, 70, 150, 320}, {650, 1490, 2470, 70, 100, 320}},
    {{700, 1220, 2600, 130, 70, 160}, {700, 1220, 2600, 130, 70, 160}},
    {{600,  990, 2570, 90, 100,  80}, {630, 1040, 2600, 90, 100,  80}},
    {{620, 1220, 2550, 80,  50, 140}, {620, 1220, 2550, 80,  50, 140}},
    {{540, 1100, 2300, 80,  70,  70}, {450,  900, 2300, 80,  70,  70}},
    {{450, 1100, 2350, 80, 100,  80}, {500, 1180, 2390, 80, 100,  80}},
    {{350, 1250, 2200, 65, 110, 140}, {320,  900, 2200, 65, 110, 140}},
    {{470, 1270, 1540, 100, 60, 110}, {420, 1310, 1540, 100, 60, 110}},
    {{660, 1200, 2550, 100, 70, 200}, {400, 1880, 2500, 70, 100, 200}},
    {{640, 1230, 2550, 80,  70, 140}, {420,  940, 2350, 80,  70,  80}},
    {{550,  960, 2400, 80,  50, 130}, {360, 1820, 2450, 60,  50, 160}},
};

const int kVowelRowForVowel[kVowelCount] = {7, 6, 1, 0, 9, 10, 2, 3, 8, 5, 7};

const char* const kVowelNames[kVowelCount] = {
    "a", "ā", "i", "ī", "u", "ū", "ē", "ai", "ō", "au", "_"
};

void vowelFormants(int32_t vowelIndex, double start[6], double end[6]) {
    int v = (vowelIndex >= 0 && vowelIndex < kVowelCount) ? vowelIndex : 0;
    const int row = kVowelRowForVowel[v];
    // Synths.vue: rows 1 and 3 hold their start set; every other row glides to the second.
    const bool hold = (row == 1 || row == 3);
    for (int i = 0; i < 6; ++i) {
        start[i] = kVowelParams[row][0][i];
        end[i] = hold ? kVowelParams[row][0][i] : kVowelParams[row][1][i];
    }
}

} // namespace idtap
