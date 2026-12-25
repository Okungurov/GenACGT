// Strict k-mer uniqueness (mappability) of a reference under Hamming distance, both strands.
// A local stand-in for GenMap (-K k -E e): for every k-mer start it finds the smallest Hamming distance to any OTHER
// k-mer of the genome (forward or reverse complement), capped at CAP. A window is unique at e when that distance > e.
// Method: pigeonhole. k is cut into B=5 blocks; two k-mers with <= 3 mismatches share at least 2 of the 5 blocks
// exactly, so every pair with distance <= 3 shares the exact key (block a, block b) for some of the 10 pairs (a,b).
// For each pair of blocks the windows are grouped by that key (hashed, sorted in buckets) and every pair inside a
// group is verified. Groups larger than GMAX (satellites, young repeats) are not verified: their windows are marked
// "crowded" and counted as NOT unique (conservative: it can only lower the unique share).
// Output: <out>.minhd (uint8 per global position: 0..CAP distance, 250 invalid (N, contig end), 251 crowded),
//         <out>.contigs (name, offset, length), stats on stdout.
// Build: clang++ -O3 -std=c++20 -march=native -o umap umap.cpp
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

static const int K = 100, B = 5, BL = 20, CAP = 4;
static const uint8_t INVALID = 250, CROWDED = 251;
static int GMAX = 1000, NT = 16, NBUCKET = 32;

struct Contig { std::string name; uint64_t off, len; };
static std::vector<uint8_t> G;   // codes 0..3, 4 = N
static std::vector<Contig> C;
static uint8_t *H;               // min distance per window start
static double now() { return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count(); }

static inline uint64_t mix(uint64_t x) { x ^= x >> 33; x *= 0xff51afd7ed558ccdULL; x ^= x >> 33; x *= 0xc4ceb9fe1a85ec53ULL; x ^= x >> 33; return x; }

static void load(const char *fa) {
  FILE *f = fopen(fa, "rb"); if (!f) { perror(fa); exit(1); }
  static char buf[1 << 20]; G.reserve(3200000000ULL);
  uint8_t tab[256]; memset(tab, 4, 256);
  tab['A'] = tab['a'] = 0; tab['C'] = tab['c'] = 1; tab['G'] = tab['g'] = 2; tab['T'] = tab['t'] = 3;
  std::string line; bool header = false, bol = true; std::string name;
  size_t n;
  while ((n = fread(buf, 1, sizeof buf, f)) > 0) {
    for (size_t i = 0; i < n; i++) {
      char c = buf[i];
      if (bol && c == '>') { header = true; name.clear(); if (!C.empty()) C.back().len = G.size() - C.back().off; bol = false; continue; }
      if (c == '\n') { if (header) { size_t sp = name.find_first_of(" \t"); C.push_back({name.substr(0, sp), G.size(), 0}); header = false; } bol = true; continue; }
      bol = false;
      if (header) name.push_back(c); else if (c != '\r') G.push_back(tab[(uint8_t)c]);
    }
  }
  if (!C.empty()) C.back().len = G.size() - C.back().off;
  fclose(f);
}

static inline uint8_t comp(uint8_t c) { return c == 4 ? 4 : 3 - c; }

// Hamming distance of oriented windows, early exit above CAP.
static inline int hd(uint64_t g1, int s1, uint64_t g2, int s2) {
  const uint8_t *a = &G[g1], *b = &G[g2]; int d = 0;
  if (s1 == s2) { for (int i = 0; i < K; i++) { d += a[i] != b[i]; if (d > CAP) return d; } }
  else { for (int i = 0; i < K; i++) { d += a[i] != comp(b[K - 1 - i]); if (d > CAP) return d; } }
  return d;
}
static inline void lower(uint64_t g, uint8_t v) {
  std::atomic_ref<uint8_t> r(H[g]); uint8_t cur = r.load(std::memory_order_relaxed);
  while (cur < INVALID ? v < cur : cur == 255) { if (r.compare_exchange_weak(cur, v, std::memory_order_relaxed)) break; }
}

struct E { uint64_t h, p; };   // p = global start << 1 | strand

int main(int argc, char **argv) {
  if (argc < 3) { fprintf(stderr, "usage: umap ref.fa out_prefix [threads] [gmax]\n"); return 1; }
  if (argc > 3) NT = atoi(argv[3]);
  if (argc > 4) GMAX = atoi(argv[4]);
  double t0 = now();
  load(argv[1]);
  uint64_t N = G.size();
  fprintf(stderr, "loaded %zu contigs, %llu bp in %.1fs\n", C.size(), (unsigned long long)N, now() - t0);
  H = (uint8_t *)malloc(N); memset(H, 255, N);
  // Valid windows: inside one contig, no N.
  uint64_t valid = 0;
  for (auto &c : C) {
    uint64_t lastN = UINT64_MAX;  // last N position seen (relative)
    for (uint64_t i = 0; i < c.len; i++) {
      uint64_t g = c.off + i; if (G[g] == 4) lastN = i;
      // window starting at i-K+1 ends at i
      if (i + 1 >= (uint64_t)K) { uint64_t s = i + 1 - K; if (lastN != UINT64_MAX && lastN >= s) H[c.off + s] = INVALID; else valid++; }
    }
    for (uint64_t i = (c.len >= (uint64_t)K ? c.len - K + 1 : 0); i < c.len; i++) H[c.off + i] = INVALID;
  }
  fprintf(stderr, "valid windows %llu\n", (unsigned long long)valid);
  // 20-mer code at global position i (forward) and of its reverse complement; computed on the fly.
  auto blk = [&](uint64_t i, int strandRc) -> uint64_t {
    uint64_t x = 0;
    if (!strandRc) for (int j = 0; j < BL; j++) x = x << 2 | (G[i + j] & 3);
    else for (int j = BL - 1; j >= 0; j--) x = x << 2 | (3 - (G[i + j] & 3));
    return x;
  };
  std::atomic<uint64_t> verified{0}, crowdedGroups{0}, crowdedWin{0};
  int combo = 0;
  for (int a = 0; a < B; a++) for (int b = a + 1; b < B; b++, combo++) {
    for (int bk = 0; bk < NBUCKET; bk++) {
      double ts = now();
      // Collect entries of this bucket, in parallel over genome slices.
      std::vector<std::vector<E>> part(NT);
      std::vector<std::thread> th;
      for (int t = 0; t < NT; t++) th.emplace_back([&, t] {
        uint64_t lo = N * t / NT, hi = N * (t + 1) / NT; auto &v = part[t]; v.reserve((hi - lo) * 2 / NBUCKET * 11 / 10);
        // Rolling forward and rc codes of the 20-mer starting at i.
        const uint64_t M = (1ULL << (2 * BL)) - 1;
        std::vector<uint64_t> fw(K + BL), rc(K + BL);  // ring of codes for starts i..i+K-1 (indexed by i % (K))
        // simple: recompute per window from ring buffer of rolling codes
        uint64_t f = 0, r = 0; int run = 0;
        std::vector<uint64_t> ringF(128), ringR(128);
        uint64_t start = lo >= (uint64_t)(K + BL) ? lo - 0 : lo;
        for (uint64_t i = start; i < std::min(N, hi + K + BL); i++) {
          uint8_t c = G[i];
          if (c == 4) { run = 0; f = r = 0; } else { f = (f << 2 | c) & M; r = (r >> 2) | ((uint64_t)(3 - c) << (2 * BL - 2)); run++; }
          if (run >= BL) { uint64_t s = i + 1 - BL; ringF[s & 127] = f; ringR[s & 127] = r; }
          // window w ends when its last block is complete: w = i + 1 - K
          if (i + 1 < (uint64_t)K) continue;
          uint64_t w = i + 1 - K; if (w < lo || w >= hi) continue;
          if (H[w] == INVALID) continue;
          // plus strand: block j at w + 20j (forward code). minus: oriented block j = rc of G[w+80-20j .. +20)
          uint64_t pa = ringF[(w + BL * a) & 127], pb = ringF[(w + BL * b) & 127];
          uint64_t h1 = mix(pa * 0x9E3779B97F4A7C15ULL ^ mix(pb + (uint64_t)combo * 0x632BE59BD9B4E019ULL));
          if ((int)(h1 >> 59) == bk && NBUCKET == 32) v.push_back({h1, w << 1});
          uint64_t ma = ringR[(w + K - BL - BL * a) & 127], mb = ringR[(w + K - BL - BL * b) & 127];
          uint64_t h2 = mix(ma * 0x9E3779B97F4A7C15ULL ^ mix(mb + (uint64_t)combo * 0x632BE59BD9B4E019ULL));
          if ((int)(h2 >> 59) == bk) v.push_back({h2, w << 1 | 1});
        }
      });
      for (auto &x : th) x.join(); th.clear();
      // Partition by next 8 bits, sort each part in parallel.
      const int SB = 256;
      std::vector<std::vector<E>> sub(SB);
      { size_t tot = 0; for (auto &v : part) tot += v.size(); for (auto &s : sub) s.reserve(tot / SB * 12 / 10); }
      for (auto &v : part) { for (auto &e : v) sub[(e.h >> 51) & 255].push_back(e); std::vector<E>().swap(v); }
      std::atomic<int> next{0};
      for (int t = 0; t < NT; t++) th.emplace_back([&] {
        int s; while ((s = next++) < SB) {
          auto &v = sub[s]; std::sort(v.begin(), v.end(), [](const E &x, const E &y) { return x.h < y.h; });
          uint64_t ver = 0;
          for (size_t i = 0; i < v.size();) {
            size_t j = i + 1; while (j < v.size() && v[j].h == v[i].h) j++;
            size_t n = j - i;
            if (n > (size_t)GMAX) {
              crowdedGroups++; for (size_t x = i; x < j; x++) { uint64_t g = v[x].p >> 1; if (H[g] != CROWDED) { std::atomic_ref<uint8_t>(H[g]).store(CROWDED, std::memory_order_relaxed); crowdedWin++; } }
            } else if (n > 1) {
              for (size_t x = i; x < j; x++) for (size_t y = x + 1; y < j; y++) {
                uint64_t g1 = v[x].p >> 1, g2 = v[y].p >> 1; if (g1 == g2) continue;
                int d = hd(g1, v[x].p & 1, g2, v[y].p & 1); ver++;
                if (d <= CAP) { lower(g1, d); lower(g2, d); }
              }
            }
            i = j;
          }
          verified += ver; std::vector<E>().swap(v);
        }
      });
      for (auto &x : th) x.join();
      fprintf(stderr, "combo %d (%d,%d) bucket %2d: %.1fs, verified %llu, crowded groups %llu\n", combo, a, b, bk, now() - ts,
              (unsigned long long)verified.load(), (unsigned long long)crowdedGroups.load());
    }
  }
  // Write outputs and stats.
  std::string out = argv[2];
  FILE *o = fopen((out + ".minhd").c_str(), "wb"); fwrite(H, 1, N, o); fclose(o);
  o = fopen((out + ".contigs").c_str(), "w"); for (auto &c : C) fprintf(o, "%s\t%llu\t%llu\n", c.name.c_str(), (unsigned long long)c.off, (unsigned long long)c.len); fclose(o);
  printf("contig\tvalid\tcrowded\tunique_e0\tunique_e1\tunique_e2\tunique_e3\n");
  uint64_t T[6] = {0};
  for (auto &c : C) {
    uint64_t s[6] = {0};
    for (uint64_t g = c.off; g < c.off + c.len; g++) {
      uint8_t h = H[g]; if (h == INVALID) continue; s[0]++;
      if (h == CROWDED) { s[1]++; continue; }
      for (int e = 0; e <= 3; e++) if (h > e) s[2 + e]++;
    }
    printf("%s\t%llu\t%llu\t%llu\t%llu\t%llu\t%llu\n", c.name.c_str(), (unsigned long long)s[0], (unsigned long long)s[1], (unsigned long long)s[2], (unsigned long long)s[3], (unsigned long long)s[4], (unsigned long long)s[5]);
    for (int i = 0; i < 6; i++) T[i] += s[i];
  }
  printf("TOTAL\t%llu\t%llu\t%llu\t%llu\t%llu\t%llu\n", (unsigned long long)T[0], (unsigned long long)T[1], (unsigned long long)T[2], (unsigned long long)T[3], (unsigned long long)T[4], (unsigned long long)T[5]);
  fprintf(stderr, "done in %.1fs, verified pairs %llu, crowded windows %llu\n", now() - t0, (unsigned long long)verified.load(), (unsigned long long)crowdedWin.load());
}
