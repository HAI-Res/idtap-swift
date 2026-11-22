// vowels.h — the Klatt formant table.
//
// Synths.vue:104-120 holds 15 rows of [[f1,f2,f3,b1,b2,b3] at note start, [...] 300 ms later].
// The transcription's vowel letters index a shorter list, which is mapped onto those rows by
// `vpIdxs`; rows 1 and 3 are held (their second set is ignored) because the web app deliberately
// suppresses the onglide for them.

#ifndef IDTAP_VOWELS_H
#define IDTAP_VOWELS_H

#include <cstdint>

namespace idtap {

constexpr int kVowelCount = 27;      // a ā i ī u ū ē ai ō au _, then 16 IPA monophthongs ("ipa:i" …)
constexpr int kVowelRows = 31;
constexpr double kVowelOnglideSeconds = 0.3;

/// vowelParams[row][0|1][f1,f2,f3,b1,b2,b3]
extern const double kVowelParams[kVowelRows][2][6];
/// vpIdxs: vowel index (0..10) → row in kVowelParams.
extern const int kVowelRowForVowel[kVowelCount];
/// The vowel letters, in the order Core's `vowel` index uses.
extern const char* const kVowelNames[kVowelCount];

/// Fills `start` and `end` with the six parameters for a vowel index; falls back to 'a'.
void vowelFormants(int32_t vowelIndex, double start[6], double end[6]);

} // namespace idtap

#endif // IDTAP_VOWELS_H
