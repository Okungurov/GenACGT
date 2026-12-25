// T2T Fast-Path prototype (experiment only, not production).
// 1. Loads the reference and umap's .minhd (min Hamming distance of every 100-mer start to any other 100-mer, both strands).
// 2. Builds unique-zone bitmasks for e=2 and e=3 (bit set = the 100-mer starting here is e-unique).
// 3. Builds an open-addressing table of canonical open syncmers (k=31, s chosen for the stride) lying at e=2-unique starts:
//    8-byte entries (31-bit fingerprint | 32-bit position | strand), load factor ~0.7. k-mers seen twice are marked ambiguous.
// 4. For every read pair: up to 2 table probes per read, ungapped 2-bit XOR/popcount verification of the whole read,
//    then pair checks. Writes one line per pair with what a Fast-Path would decide, for every threshold.
// Usage: fp ref.fa umap_prefix R1.fq R2.fq out.tsv [stride] [split_e split_mm split_prefix]
// Build: clang++ -O3 -std=c++20 -mcpu=native -o fp fp.cpp
#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <thread>
#include <vector>

static const int K = 100, KS = 31, END = 5, MAXMM = 3;
static const uint8_t INVALID = 250, CROWDED = 251;
static int NT = 16;
struct Contig { std::string name; uint64_t off, len; };
static std::vector<Contig> C;
static std::vector<uint8_t> G;          // 0..3, 4 = N
static std::vector<uint64_t> P;         // 2-bit packed reference, 32 bases per word, base i at bits 2*(i%32)
static std::vector<uint64_t> U2, U3;    // unique bitmasks
static double now() { return std::chrono::duration<double>(std::chrono::steady_clock::now().time_since_epoch()).count(); }
static inline uint64_t mix(uint64_t x) { x ^= x >> 33; x *= 0xff51afd7ed558ccdULL; x ^= x >> 33; x *= 0xc4ceb9fe1a85ec53ULL; x ^= x >> 33; return x; }

static void load(const char *fa) {
  FILE *f = fopen(fa, "rb"); if (!f) { perror(fa); exit(1); }
  static char buf[1 << 20]; G.reserve(3200000000ULL);
  uint8_t tab[256]; memset(tab, 4, 256);
  tab['A'] = tab['a'] = 0; tab['C'] = tab['c'] = 1; tab['G'] = tab['g'] = 2; tab['T'] = tab['t'] = 3;
  bool header = false, bol = true; std::string name; size_t n;
  while ((n = fread(buf, 1, sizeof buf, f)) > 0)
    for (size_t i = 0; i < n; i++) {
      char c = buf[i];
      if (bol && c == '>') { header = true; name.clear(); if (!C.empty()) C.back().len = G.size() - C.back().off; bol = false; continue; }
      if (c == '\n') { if (header) { C.push_back({name.substr(0, name.find_first_of(" \t")), G.size(), 0}); header = false; } bol = true; continue; }
      bol = false; if (header) name.push_back(c); else if (c != '\r') G.push_back(tab[(uint8_t)c]);
    }
  if (!C.empty()) C.back().len = G.size() - C.back().off;
  fclose(f);
}
static int contigOf(uint64_t g) { int lo = 0, hi = C.size() - 1; while (lo < hi) { int m = (lo + hi + 1) / 2; if (C[m].off <= g) lo = m; else hi = m - 1; } return lo; }
static inline bool bit(const std::vector<uint64_t> &u, uint64_t i) { return u[i >> 6] >> (i & 63) & 1; }
// All bits in [a, b] set?
static bool allSet(const std::vector<uint64_t> &u, uint64_t a, uint64_t b) {
  for (uint64_t i = a; i <= b;) {
    if ((i & 63) == 0 && i + 63 <= b) { if (u[i >> 6] != ~0ULL) return false; i += 64; }
    else { if (!bit(u, i)) return false; i++; }
  }
  return true;
}
// 32 reference bases starting at g (2-bit packed, unaligned).
static inline uint64_t refWord(uint64_t g) {
  uint64_t w = g >> 5, s = (g & 31) * 2;
  return s ? (P[w] >> s) | (P[w + 1] << (64 - s)) : P[w];
}

// ---------- syncmer table ----------
static int SS = 14;  // s for open syncmers: density 1/(KS-SS+1)
static std::vector<uint64_t> T; static uint64_t TMASK;
static const uint64_t EMPTY = 0, AMBIG_POS = 0xFFFFFFFFULL;
static inline uint64_t kmerHash(uint64_t canon) { return mix(canon ^ 0x5bd1e9955bd1e995ULL); }
// Is the canonical k-mer an open syncmer? smers: hashes of s-mers of the oriented canonical string.
template <class F> static void syncmers(const uint8_t *s, int len, F emit) {
  // s: codes 0..3 (4 = N). For each k-mer start i: fwd code, rc code; canonical = min; syncmer if the min-hash s-mer
  // of the canonical string is at its offset 0.
  if (len < KS) return;
  const uint64_t KM = (1ULL << (2 * KS)) - 1, SM = (1ULL << (2 * SS)) - 1;
  thread_local std::vector<uint64_t> hf, hr; if ((int)hf.size() < len) { hf.resize(len); hr.resize(len); }
  uint64_t f = 0, r = 0; int run = 0;
  for (int i = 0; i < len; i++) {
    uint8_t c = s[i];
    if (c > 3) { run = 0; f = r = 0; continue; }
    f = (f << 2 | c) & SM; r = (r >> 2) | ((uint64_t)(3 - c) << (2 * SS - 2)); run++;
    if (run >= SS) { int j = i + 1 - SS; hf[j] = mix(f); hr[j] = mix(r); }
  }
  f = r = 0; run = 0;
  for (int i = 0; i < len; i++) {
    uint8_t c = s[i];
    if (c > 3) { run = 0; f = r = 0; continue; }
    f = (f << 2 | c) & KM; r = (r >> 2) | ((uint64_t)(3 - c) << (2 * KS - 2)); run++;
    if (run < KS) continue;
    int st = i + 1 - KS; bool fwd = f <= r;
    // canonical string offset 0 = fwd s-mer at st (fwd) or rc s-mer at st+KS-SS (rc)
    int nS = KS - SS + 1; uint64_t best = ~0ULL; int bi = -1;
    (void)best; (void)bi; bool sync = true;
    if (fwd) { uint64_t h0 = hf[st]; for (int j = 1; j < nS; j++) if (hf[st + j] <= h0) { sync = false; break; } if (sync && !emit(st, f, 0)) return; }
    else { uint64_t h0 = hr[st + KS - SS]; for (int j = 1; j < nS; j++) if (hr[st + KS - SS - j] <= h0) { sync = false; break; } if (sync && !emit(st, r, 1)) return; }
  }
}
static void tableInsert(uint64_t canon, uint64_t g, int strand) {
  uint64_t h = kmerHash(canon), i = h & TMASK, fp = (h >> 33) | 1;  // fp: 31 bits, never 0
  uint64_t e = fp << 33 | (g << 1) | strand;
  for (;;) {
    std::atomic_ref<uint64_t> a(T[i]); uint64_t cur = a.load(std::memory_order_relaxed);
    if (cur == EMPTY) { if (a.compare_exchange_strong(cur, e)) return; continue; }
    if ((cur >> 33) == fp) {  // same k-mer (or a fingerprint twin): ambiguous
      uint64_t amb = fp << 33 | (AMBIG_POS << 1);
      a.store(amb, std::memory_order_relaxed); return;
    }
    i = (i + 1) & TMASK;
  }
}
static bool tableFind(uint64_t canon, uint64_t &g, int &strand, int &probes) {
  uint64_t h = kmerHash(canon), i = h & TMASK, fp = (h >> 33) | 1;
  for (;;) {
    uint64_t cur = T[i]; probes++;
    if (cur == EMPTY) return false;
    if ((cur >> 33) == fp) { uint64_t p = (cur >> 1) & 0xFFFFFFFFULL; if (p == AMBIG_POS) return false; g = p; strand = cur & 1; return true; }
    i = (i + 1) & TMASK;
  }
}

// ---------- reads ----------
struct Read { std::string name, seq, qual; };
static bool readFq(FILE *f, Read &r) {
  static char line[1 << 16];
  if (!fgets(line, sizeof line, f)) return false;
  r.name = line + 1; r.name = r.name.substr(0, r.name.find_first_of(" \t\n/"));
  fgets(line, sizeof line, f); r.seq = line; while (!r.seq.empty() && (r.seq.back() == '\n' || r.seq.back() == '\r')) r.seq.pop_back();
  fgets(line, sizeof line, f); fgets(line, sizeof line, f); r.qual = line; while (!r.qual.empty() && (r.qual.back() == '\n' || r.qual.back() == '\r')) r.qual.pop_back();
  return true;
}
struct Hit { bool ok = false; int contig = -1; uint64_t g = 0; int rev = 0, mm = 99, endmm = 0, len = 0, probes = 0, syncs = 0; };
static uint8_t enc[256];
// Ungapped verification of read (oriented codes q, length L) at global g: mismatches (N counts) and whether one is in the outer END bp.
static void verify(const uint8_t *q, const std::vector<uint64_t> &qp, int L, uint64_t g, int &mm, int &endmm) {
  mm = 0; endmm = 0;
  for (int w = 0; w * 32 < L; w++) {
    int n = std::min(32, L - w * 32);
    uint64_t x = refWord(g + w * 32) ^ qp[w];
    x = (x | x >> 1) & 0x5555555555555555ULL;
    if (n < 32) x &= (1ULL << (2 * n)) - 1;
    while (x) {
      int b = __builtin_ctzll(x) / 2; int pos = w * 32 + b; mm++;
      if (pos < END || pos >= L - END) endmm = 1;
      if (mm > MAXMM) return;
      x &= x - 1;
    }
  }
  for (int i = 0; i < L; i++) if (q[i] > 3) { mm++; if (i < END || i >= L - END) endmm = 1; }  // N in the read
}
static Hit locate(const Read &r) {
  Hit h; int L = r.seq.size(); h.len = L;
  thread_local std::vector<uint8_t> q, rc; q.resize(L); rc.resize(L);
  for (int i = 0; i < L; i++) q[i] = enc[(uint8_t)r.seq[i]];
  for (int i = 0; i < L; i++) rc[i] = q[L - 1 - i] > 3 ? 4 : 3 - q[L - 1 - i];
  thread_local std::vector<uint64_t> qp, rp; bool packed = false;
  auto pack = [&](const std::vector<uint8_t> &s, std::vector<uint64_t> &p) { p.assign((L + 31) / 32, 0); for (int i = 0; i < L; i++) p[i >> 5] |= (uint64_t)(s[i] & 3) << (2 * (i & 31)); };
  int found = 0;
  uint64_t tried[2] = {~0ULL, ~0ULL};
  syncmers(q.data(), L, [&](int st, uint64_t canon, int canonRc) {
    if (found >= 2 || h.ok) return false;
    h.syncs++;
    uint64_t g; int ts; if (!tableFind(canon, g, ts, h.probes)) return true;
    found++;
    // Read k-mer at st, canonical orientation canonRc; reference k-mer at g, canonical orientation ts.
    int rev = canonRc ^ ts; int64_t start;
    if (!rev) start = (int64_t)g - st; else start = (int64_t)g - (L - st - KS);
    if (start < 0 || (uint64_t)start + L > G.size()) return true;
    if ((uint64_t)start == tried[0] && rev == (int)tried[1]) return true;
    tried[0] = start; tried[1] = rev;
    int c = contigOf(start); if ((uint64_t)start + L > C[c].off + C[c].len) return true;
    if (!packed) { pack(q, qp); pack(rc, rp); packed = true; }
    int mm, endmm; verify(rev ? rc.data() : q.data(), rev ? rp : qp, L, start, mm, endmm);
    if (mm <= MAXMM && (!h.ok || mm < h.mm)) { h.ok = true; h.contig = c; h.g = start; h.rev = rev; h.mm = mm; h.endmm = endmm; }
    return !h.ok;
  });
  return h;
}

int main(int argc, char **argv) {
  if (argc < 6) { fprintf(stderr, "usage: fp ref.fa umap_prefix R1.fq R2.fq out.tsv [stride] [split_e split_mm split_prefix]\n"); return 1; }
  int stride = argc > 6 ? atoi(argv[6]) : 18; SS = KS + 1 - stride;
  memset(enc, 4, 256); enc['A'] = enc['a'] = 0; enc['C'] = enc['c'] = 1; enc['G'] = enc['g'] = 2; enc['T'] = enc['t'] = 3;
  double t0 = now();
  load(argv[1]); uint64_t N = G.size();
  P.assign(N / 32 + 2, 0); for (uint64_t i = 0; i < N; i++) P[i >> 5] |= (uint64_t)(G[i] & 3) << (2 * (i & 31));
  {
    std::vector<uint8_t> H(N); FILE *f = fopen((std::string(argv[2]) + ".minhd").c_str(), "rb"); fread(H.data(), 1, N, f); fclose(f);
    U2.assign(N / 64 + 1, 0); U3.assign(N / 64 + 1, 0);
    for (uint64_t i = 0; i < N; i++) { uint8_t h = H[i]; if (h == INVALID || h == CROWDED) continue; if (h > 2) U2[i >> 6] |= 1ULL << (i & 63); if (h > 3) U3[i >> 6] |= 1ULL << (i & 63); }
  }
  double tLoad = now() - t0;
  // Count syncmers in unique zones (e=2 and e=3) and build the table from e=2.
  std::vector<uint64_t> cnt2(NT), cnt3(NT);
  std::vector<std::vector<std::pair<uint64_t, uint64_t>>> buf(NT);  // collected (canon, g<<1|strand) per thread
  {
    std::vector<std::thread> th;
    for (int t = 0; t < NT; t++) th.emplace_back([&, t] {
      for (size_t ci = 0; ci < C.size(); ci++) {
        auto &c = C[ci]; uint64_t lo = c.len * t / NT, hi = c.len * (t + 1) / NT; if (hi <= lo) continue;
        uint64_t e = std::min(c.len, hi + KS - 1);
        syncmers(&G[c.off + lo], e - lo, [&](int st, uint64_t canon, int rc) {
          uint64_t g = c.off + lo + st; if (lo + st >= hi) return false;
          if (bit(U2, g)) { cnt2[t]++; buf[t].push_back({canon, g << 1 | rc}); }
          if (bit(U3, g)) cnt3[t]++;
          return true;
        });
      }
    });
    for (auto &x : th) x.join();
  }
  uint64_t n2 = 0, n3 = 0; for (int t = 0; t < NT; t++) n2 += cnt2[t], n3 += cnt3[t];
  uint64_t slots = 1; while (slots < (uint64_t)(n2 / 0.7)) slots <<= 1;
  // Exact sizing at load 0.7 (not a power of two) is reported too.
  T.assign(slots, EMPTY); TMASK = slots - 1;
  {
    std::vector<std::thread> th;
    for (int t = 0; t < NT; t++) th.emplace_back([&, t] { for (auto &x : buf[t]) tableInsert(x.first, x.second >> 1, x.second & 1); std::vector<std::pair<uint64_t, uint64_t>>().swap(buf[t]); });
    for (auto &x : th) x.join();
  }
  uint64_t amb = 0; for (auto e : T) if (e != EMPTY && ((e >> 1) & 0xFFFFFFFFULL) == AMBIG_POS) amb++;
  double tBuild = now() - t0 - tLoad;
  fprintf(stderr, "stride %d (k=%d s=%d): syncmers in e2-unique %llu, e3-unique %llu, table slots %llu (%.2f GB pow2; %.2f GB at exact 0.7), ambiguous %llu; bitmask %.0f MB each; load %.1fs build %.1fs\n",
          stride, KS, SS, (unsigned long long)n2, (unsigned long long)n3, (unsigned long long)slots, slots * 8 / 1e9, n2 / 0.7 * 8 / 1e9,
          (unsigned long long)amb, U2.size() * 8 / 1e6, tLoad, tBuild);
  // Reads.
  FILE *f1 = fopen(argv[3], "r"), *f2 = fopen(argv[4], "r");
  std::vector<Read> r1, r2; Read a, b;
  while (readFq(f1, a) && readFq(f2, b)) { r1.push_back(a); r2.push_back(b); }
  fclose(f1); fclose(f2);
  size_t np = r1.size();
  std::vector<Hit> h1(np), h2(np);
  // Microbenchmark: single thread first (lookup + verification only), then all threads.
  double tb = now(); size_t nb = std::min<size_t>(np, 200000);
  for (size_t i = 0; i < nb; i++) { h1[i] = locate(r1[i]); h2[i] = locate(r2[i]); }
  double single = (now() - tb) / nb;
  tb = now();
  {
    std::atomic<size_t> next{0}; std::vector<std::thread> th;
    for (int t = 0; t < NT; t++) th.emplace_back([&] { size_t i; while ((i = next.fetch_add(1024)) < np) for (size_t j = i; j < std::min(np, i + 1024); j++) { h1[j] = locate(r1[j]); h2[j] = locate(r2[j]); } });
    for (auto &x : th) x.join();
  }
  double multi = now() - tb;
  fprintf(stderr, "pairs %zu: single thread %.0f ns/pair (lookup+verify, both reads); %d threads %.2fs (%.0f ns/pair wall)\n", np, single * 1e9, NT, multi, multi / np * 1e9);
  // Insert-size distribution from pairs that look concordant (FR, same contig, both found, mm<=1).
  std::vector<int64_t> is;
  auto pairInfo = [&](size_t i, int64_t &isz, bool &fr) {
    const Hit &x = h1[i], &y = h2[i]; fr = false; isz = 0;
    if (!x.ok || !y.ok || x.contig != y.contig || x.rev == y.rev) return;
    const Hit &F = x.rev ? y : x, &R = x.rev ? x : y;
    int64_t s = F.g, e = R.g + R.len;
    if (R.g + R.len < F.g + F.len || R.g < F.g) return;  // must point at each other
    fr = true; isz = e - s;
  };
  for (size_t i = 0; i < np; i++) { int64_t s; bool fr; pairInfo(i, s, fr); if (fr && h1[i].mm <= 1 && h2[i].mm <= 1) is.push_back(s); }
  std::sort(is.begin(), is.end());
  double med = is.empty() ? 0 : is[is.size() / 2];
  std::vector<double> dev; for (auto v : is) dev.push_back(fabs(v - med)); std::sort(dev.begin(), dev.end());
  double sigma = dev.empty() ? 0 : dev[dev.size() / 2] * 1.4826;
  fprintf(stderr, "insert size: median %.0f, sigma(MAD) %.1f, window %.0f..%.0f\n", med, sigma, med - 4 * sigma, med + 4 * sigma);
  FILE *o = fopen(argv[5], "w");
  fprintf(o, "qname\tcontig\tpos1\trev1\tmm1\tend1\tpos2\trev2\tmm2\tend2\tisize\tfr\tinwin\tuniq2\tuniq3\tlen1\tlen2\tprobes\n");
  int splitE = argc > 9 ? atoi(argv[7]) : -1, splitMM = argc > 9 ? atoi(argv[8]) : 0;
  FILE *s1 = 0, *s2 = 0, *s3 = 0, *s4 = 0;
  if (splitE >= 0) { std::string p = argv[9]; s1 = fopen((p + ".pass.R1.fq").c_str(), "w"); s2 = fopen((p + ".pass.R2.fq").c_str(), "w"); s3 = fopen((p + ".hard.R1.fq").c_str(), "w"); s4 = fopen((p + ".hard.R2.fq").c_str(), "w"); }
  for (size_t i = 0; i < np; i++) {
    const Hit &x = h1[i], &y = h2[i]; int64_t isz; bool fr; pairInfo(i, isz, fr);
    bool inwin = fr && isz >= med - 4 * sigma && isz <= med + 4 * sigma;
    int u2 = 0, u3 = 0;
    if (fr) {
      bool ok2 = x.len >= K && y.len >= K && allSet(U2, x.g, x.g + x.len - K) && allSet(U2, y.g, y.g + y.len - K);
      bool ok3 = ok2 && allSet(U3, x.g, x.g + x.len - K) && allSet(U3, y.g, y.g + y.len - K);
      u2 = ok2; u3 = ok3;
    }
    fprintf(o, "%s\t%s\t%lld\t%d\t%d\t%d\t%lld\t%d\t%d\t%d\t%lld\t%d\t%d\t%d\t%d\t%d\t%d\t%d\n", r1[i].name.c_str(), x.ok ? C[x.contig].name.c_str() : "*",
            x.ok ? (long long)(x.g - C[x.contig].off + 1) : 0LL, x.rev, x.mm, x.endmm, y.ok ? (long long)(y.g - C[y.contig].off + 1) : 0LL, y.rev, y.mm, y.endmm,
            (long long)isz, fr, inwin, u2, u3, x.len, y.len, x.probes + y.probes);
    if (s1) {
      bool pass = inwin && (splitE == 2 ? u2 : u3) && x.mm <= splitMM && y.mm <= splitMM && !x.endmm && !y.endmm;
      FILE *a1 = pass ? s1 : s3, *a2 = pass ? s2 : s4;
      fprintf(a1, "@%s/1\n%s\n+\n%s\n", r1[i].name.c_str(), r1[i].seq.c_str(), r1[i].qual.c_str());
      fprintf(a2, "@%s/2\n%s\n+\n%s\n", r2[i].name.c_str(), r2[i].seq.c_str(), r2[i].qual.c_str());
    }
  }
  fclose(o); if (s1) { fclose(s1); fclose(s2); fclose(s3); fclose(s4); }
  fprintf(stderr, "total %.1fs\n", now() - t0);
}
