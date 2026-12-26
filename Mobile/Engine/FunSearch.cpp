#include "FunSearch.h"

#include <algorithm>
#include <cstdlib>
#include <cstring>
#include <sstream>

namespace fun {

namespace {

constexpr int kValue[] = {0, 100, 320, 330, 500, 950, 0};
constexpr int kKnight[8][2] = {{1, 2}, {2, 1}, {2, -1}, {1, -2}, {-1, -2}, {-2, -1}, {-2, 1}, {-1, 2}};
constexpr int kRay[8][2] = {{0, 1}, {1, 0}, {0, -1}, {-1, 0}, {1, 1}, {1, -1}, {-1, -1}, {-1, 1}};  // straight, then diagonal

struct Tables {
    int8_t knight[64][9], king[64][9];      // -1 terminated
    int8_t ray[64][8][8];                   // -1 terminated
    uint64_t piece[13][64], side, castling[16], enPassant[8];

    Tables() {
        auto fill = [](int8_t *out, const int (*steps)[2], int square) {
            int n = 0;
            for (int i = 0; i < 8; ++i) {
                int f = square % 8 + steps[i][0], r = square / 8 + steps[i][1];
                if (f >= 0 && f < 8 && r >= 0 && r < 8) out[n++] = int8_t(r * 8 + f);
            }
            out[n] = -1;
        };
        for (int s = 0; s < 64; ++s) {
            fill(knight[s], kKnight, s);
            fill(king[s], kRay, s);
            for (int d = 0; d < 8; ++d) {
                int n = 0, f = s % 8 + kRay[d][0], r = s / 8 + kRay[d][1];
                for (; f >= 0 && f < 8 && r >= 0 && r < 8; f += kRay[d][0], r += kRay[d][1])
                    ray[s][d][n++] = int8_t(r * 8 + f);
                if (n < 8) ray[s][d][n] = -1;
            }
        }
        uint64_t state = 0x5669656E6E61ull;     // "Vienna"
        auto next = [&state] {                  // splitmix64
            uint64_t z = (state += 0x9E3779B97F4A7C15ull);
            z = (z ^ (z >> 30)) * 0xBF58476D1CE4E5B9ull;
            z = (z ^ (z >> 27)) * 0x94D049BB133111EBull;
            return z ^ (z >> 31);
        };
        for (auto &row : piece) for (auto &k : row) k = next();
        for (auto &k : castling) k = next();
        for (auto &k : enPassant) k = next();
        side = next();
    }
};
const Tables T;

int sideOf(int8_t p) { return p < 0; }
int kindOf(int8_t p) { return p < 0 ? -p : p; }

/// Castling rights that survive a move touching this square.
int rightsKept(int square) {
    switch (square) {
    case 0: return ~2;
    case 4: return ~3;
    case 7: return ~1;
    case 56: return ~8;
    case 60: return ~12;
    case 63: return ~4;
    default: return ~0;
    }
}

}

std::string Move::text() const {
    std::string s;
    s += char('a' + from % 8); s += char('1' + from / 8);
    s += char('a' + to % 8); s += char('1' + to / 8);
    if (promotion) s += " pnbrqk"[promotion];
    return s;
}

// MARK: Position

Position::Position() { setFEN("rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1"); }

bool Position::setFEN(const std::string &fen) {
    std::istringstream in(fen);
    std::string pieces, turn, rights = "-", passant = "-";
    int fifty = 0, full = 1;
    if (!(in >> pieces >> turn)) return false;
    in >> rights >> passant >> fifty >> full;
    std::array<int8_t, 64> next{};
    int kings[2] = {-1, -1}, f = 0, r = 7;
    for (char c : pieces) {
        if (c == '/') { f = 0; --r; continue; }
        if (c >= '1' && c <= '8') { f += c - '0'; continue; }
        const char *at = strchr("pnbrqk", c | 32);
        if (!at || f > 7 || r < 0) return false;
        int kind = int(at - "pnbrqk") + 1;
        bool black = c & 32;
        int square = r * 8 + f++;
        next[square] = int8_t(black ? -kind : kind);
        if (kind == King) {
            if (kings[black] >= 0) return false;
            kings[black] = square;
        }
    }
    if (kings[0] < 0 || kings[1] < 0) return false;
    board = next;
    king[0] = kings[0]; king[1] = kings[1];
    side = turn == "b";
    castling = 0;
    for (char c : rights)
        if (const char *at = c == '-' ? nullptr : strchr("KQkq", c)) castling |= int8_t(1 << (at - "KQkq"));
    enPassant = passant.size() == 2 ? int8_t(passant[0] - 'a' + 8 * (passant[1] - '1')) : -1;
    // As in play, only kept when a pawn could actually take.
    if (enPassant >= 0) {
        int pawn = enPassant + (side ? 8 : -8), f = enPassant % 8, taker = side ? -Pawn : Pawn;
        if (pawn < 0 || pawn > 63 || !((f > 0 && board[pawn - 1] == taker) || (f < 7 && board[pawn + 1] == taker)))
            enPassant = -1;
    }
    clock = int8_t(std::min(fifty, 120));
    number = std::max(full, 1);
    history.clear();
    key = computeKey();
    return true;
}

std::string Position::fen() const {
    std::string s;
    for (int r = 7; r >= 0; --r) {
        int empty = 0;
        for (int f = 0; f < 8; ++f) {
            int8_t p = board[r * 8 + f];
            if (!p) { ++empty; continue; }
            if (empty) s += char('0' + empty);
            empty = 0;
            char c = " pnbrqk"[kindOf(p)];
            s += p > 0 ? char(c - 32) : c;
        }
        if (empty) s += char('0' + empty);
        if (r) s += '/';
    }
    s += side ? " b " : " w ";
    for (int i = 0; i < 4; ++i) if (castling >> i & 1) s += "KQkq"[i];
    if (!castling) s += '-';
    s += ' ';
    if (enPassant < 0) s += '-';
    else { s += char('a' + enPassant % 8); s += char('1' + enPassant / 8); }
    return s + ' ' + std::to_string(int(clock)) + ' ' + std::to_string(number);
}

uint64_t Position::computeKey() const {
    uint64_t k = T.castling[castling] ^ (side ? T.side : 0);
    for (int s = 0; s < 64; ++s) if (board[s]) k ^= T.piece[board[s] + 6][s];
    if (enPassant >= 0) k ^= T.enPassant[enPassant % 8];
    return k;
}

bool Position::attacked(int square, int by) const {
    int sign = by ? -1 : 1;
    int f = square % 8, r = square / 8 - sign;
    if (r >= 0 && r < 8) {
        if (f > 0 && board[r * 8 + f - 1] == sign * Pawn) return true;
        if (f < 7 && board[r * 8 + f + 1] == sign * Pawn) return true;
    }
    for (const int8_t *t = T.knight[square]; *t >= 0; ++t) if (board[*t] == sign * Knight) return true;
    for (const int8_t *t = T.king[square]; *t >= 0; ++t) if (board[*t] == sign * King) return true;
    for (int d = 0; d < 8; ++d) {
        for (int i = 0; i < 7 && T.ray[square][d][i] >= 0; ++i) {
            int p = board[T.ray[square][d][i]] * sign;
            if (!p) continue;
            if (p == Queen || p == (d < 4 ? Rook : Bishop)) return true;
            break;
        }
    }
    return false;
}

void Position::generate(Move *out, int &n, bool capturesOnly) const {
    n = 0;
    int sign = side ? -1 : 1;
    auto add = [&](int from, int to) { out[n++] = {uint8_t(from), uint8_t(to), None}; };
    auto pawn = [&](int from, int to) {
        if (to / 8 == (side ? 0 : 7))
            for (int8_t k : {Queen, Knight, Rook, Bishop}) out[n++] = {uint8_t(from), uint8_t(to), k};
        else
            add(from, to);
    };
    for (int s = 0; s < 64; ++s) {
        int p = board[s] * sign;
        if (p <= 0) continue;
        switch (p) {
        case Pawn: {
            int forward = s + 8 * sign, f = s % 8;
            if (!board[forward]) {
                if (!capturesOnly || forward / 8 == (side ? 0 : 7)) pawn(s, forward);
                if (!capturesOnly && s / 8 == (side ? 6 : 1) && !board[forward + 8 * sign]) add(s, forward + 8 * sign);
            }
            if (f > 0 && (board[forward - 1] * sign < 0 || forward - 1 == enPassant)) pawn(s, forward - 1);
            if (f < 7 && (board[forward + 1] * sign < 0 || forward + 1 == enPassant)) pawn(s, forward + 1);
            break;
        }
        case Knight:
        case King:
            for (const int8_t *t = p == Knight ? T.knight[s] : T.king[s]; *t >= 0; ++t) {
                int q = board[*t] * sign;
                if (q < 0 || (!q && !capturesOnly)) add(s, *t);
            }
            break;
        default:
            for (int d = p == Bishop ? 4 : 0; d < (p == Rook ? 4 : 8); ++d)
                for (int i = 0; i < 7 && T.ray[s][d][i] >= 0; ++i) {
                    int to = T.ray[s][d][i], q = board[to] * sign;
                    if (q > 0) break;
                    if (q < 0 || !capturesOnly) add(s, to);
                    if (q) break;
                }
        }
    }
    if (capturesOnly || !castling) return;
    int home = side ? 60 : 4;
    if (king[side] != home || attacked(home, !side)) return;
    if ((castling & (side ? 4 : 1)) && !board[home + 1] && !board[home + 2] && !attacked(home + 1, !side))
        add(home, home + 2);
    if ((castling & (side ? 8 : 2)) && !board[home - 1] && !board[home - 2] && !board[home - 3] && !attacked(home - 1, !side))
        add(home, home - 2);
}

void Position::generate(std::vector<Move> &out, bool capturesOnly) const {
    Move list[256];
    int n;
    generate(list, n, capturesOnly);
    out.assign(list, list + n);
}

bool Position::make(const Move &m, Undo &u) {
    int8_t p = board[m.from], taken = board[m.to];
    int sign = side ? -1 : 1, kind = kindOf(p);
    u = {taken, castling, enPassant, clock, key};
    history.push_back(key);
    if (enPassant >= 0) key ^= T.enPassant[enPassant % 8];
    key ^= T.castling[castling] ^ T.side ^ T.piece[p + 6][m.from];
    if (taken) key ^= T.piece[taken + 6][m.to];
    board[m.from] = 0;
    int8_t placed = m.promotion ? int8_t(m.promotion * sign) : p;
    board[m.to] = placed;
    key ^= T.piece[placed + 6][m.to];
    clock = kind == Pawn || taken ? 0 : int8_t(clock + 1);
    int8_t passant = -1;
    if (kind == Pawn) {
        if (m.to == enPassant && !taken) {
            int victim = m.to - 8 * sign;
            key ^= T.piece[board[victim] + 6][victim];
            board[victim] = 0;
        } else if (abs(m.to - m.from) == 16) {
            // Only recorded when a capture is possible, so repetitions compare correctly.
            int f = m.to % 8;
            if ((f > 0 && board[m.to - 1] == -sign * Pawn) || (f < 7 && board[m.to + 1] == -sign * Pawn))
                passant = int8_t((m.from + m.to) / 2);
        }
    } else if (kind == King) {
        king[side] = m.to;
        if (abs(m.to - m.from) == 2) {
            int from = m.to > m.from ? m.to + 1 : m.to - 2, to = (m.from + m.to) / 2;
            key ^= T.piece[board[from] + 6][from] ^ T.piece[board[from] + 6][to];
            board[to] = board[from];
            board[from] = 0;
        }
    }
    castling &= int8_t(rightsKept(m.from) & rightsKept(m.to));
    enPassant = passant;
    key ^= T.castling[castling];
    if (passant >= 0) key ^= T.enPassant[passant % 8];
    if (side) ++number;
    side ^= 1;
    if (attacked(king[!side], side)) { unmake(m, u); return false; }
    return true;
}

void Position::unmake(const Move &m, const Undo &u) {
    side ^= 1;
    if (side) --number;
    int sign = side ? -1 : 1;
    int8_t p = m.promotion ? int8_t(Pawn * sign) : board[m.to];
    board[m.from] = p;
    board[m.to] = u.captured;
    if (kindOf(p) == Pawn && m.to == u.enPassant && !u.captured) {
        board[m.to - 8 * sign] = int8_t(-sign * Pawn);
    } else if (kindOf(p) == King) {
        king[side] = m.from;
        if (abs(m.to - m.from) == 2) {
            int from = m.to > m.from ? m.to + 1 : m.to - 2, to = (m.from + m.to) / 2;
            board[from] = board[to];
            board[to] = 0;
        }
    }
    castling = u.castling; enPassant = u.enPassant; clock = u.clock; key = u.key;
    history.pop_back();
}

void Position::makeNull(Undo &u) {
    u = {0, castling, enPassant, clock, key};
    history.push_back(key);
    if (enPassant >= 0) key ^= T.enPassant[enPassant % 8];
    key ^= T.side;
    enPassant = -1;
    clock = 0;      // nothing before a pass counts as a repetition
    side ^= 1;
}

void Position::unmakeNull(const Undo &u) {
    side ^= 1;
    enPassant = u.enPassant; clock = u.clock; key = u.key;
    history.pop_back();
}

std::vector<Move> Position::legalMoves() {
    std::vector<Move> all, legal;
    generate(all, false);
    Undo u;
    for (const Move &m : all)
        if (make(m, u)) { unmake(m, u); legal.push_back(m); }
    return legal;
}

bool Position::play(const std::string &written) {
    // The app's board records White's promotions as e7e8Q.
    std::string text = written;
    if (text.size() == 5) text[4] |= 32;
    for (const Move &m : legalMoves())
        if (m.text() == text) { Undo u; return make(m, u); }
    return false;
}

int Position::repetitions() const {
    int count = 1, n = int(history.size());
    for (int back = 4; back <= clock && back <= n; back += 2) count += history[n - back] == key;
    return count;
}

bool Position::insufficientMaterial() const {
    int minors = 0;
    for (int8_t p : board) {
        int k = kindOf(p);
        if (k == Pawn || k == Rook || k == Queen) return false;
        minors += k == Knight || k == Bishop;
    }
    return minors < 2;
}

uint64_t Position::perft(int depth) {
    Move list[256];
    int n;
    generate(list, n, false);
    uint64_t total = 0;
    Undo u;
    for (int i = 0; i < n; ++i) {
        if (!make(list[i], u)) continue;
        total += depth > 1 ? perft(depth - 1) : 1;
        unmake(list[i], u);
    }
    return total;
}

int Position::leastAttacker(int square, int by, const std::array<int8_t, 64> &b) const {
    int sign = by ? -1 : 1, f = square % 8, r = square / 8 - sign;
    if (r >= 0 && r < 8) {
        if (f > 0 && b[r * 8 + f - 1] == sign * Pawn) return r * 8 + f - 1;
        if (f < 7 && b[r * 8 + f + 1] == sign * Pawn) return r * 8 + f + 1;
    }
    for (const int8_t *t = T.knight[square]; *t >= 0; ++t) if (b[*t] == sign * Knight) return *t;
    int best = -1, kind = King;
    for (int d = 0; d < 8; ++d)
        for (int i = 0; i < 7 && T.ray[square][d][i] >= 0; ++i) {
            int at = T.ray[square][d][i], p = b[at] * sign;
            if (!p) continue;
            if ((p == Queen || p == (d < 4 ? Rook : Bishop)) && p < kind) { best = at; kind = p; }
            break;
        }
    if (best >= 0) return best;
    for (const int8_t *t = T.king[square]; *t >= 0; ++t) if (b[*t] == sign * King) return *t;
    return -1;
}

int Position::exchange(int square, int by) const {
    std::array<int8_t, 64> b = board;
    int gain[32], depth = 0, turn = by;
    int standing = kindOf(b[square]);
    if (!standing) return 0;
    gain[0] = 0;
    int target = kValue[standing];
    while (depth < 31) {
        int from = leastAttacker(square, turn, b);
        if (from < 0) break;
        int kind = kindOf(b[from]);
        // A king can't take a defended piece.
        if (kind == King) {
            auto after = b;
            after[square] = b[from]; after[from] = 0;
            if (leastAttacker(square, !turn, after) >= 0) break;
        }
        ++depth;
        gain[depth] = target - gain[depth - 1];
        target = kind == King ? 10000 : kValue[kind];
        b[square] = b[from]; b[from] = 0;
        turn ^= 1;
    }
    // gain[i] is what the i-th capturer nets if everything stops there; each side may stop early.
    for (int i = depth; i > 1; --i) gain[i - 1] = std::min(gain[i - 1], -gain[i]);
    return depth ? std::max(gain[1], 0) : 0;
}

int Position::evaluate() const {
    int middle = 0, end = 0, phase = 0;
    int pawnFiles[2][10] = {}, bishops[2] = {};
    int most[2][10], least[2][10];              // furthest-advanced and rearmost pawn rank by file
    for (int c = 0; c < 2; ++c) for (int f = 0; f < 10; ++f) { most[c][f] = -1; least[c][f] = 8; }
    for (int s = 0; s < 64; ++s) {
        if (kindOf(board[s]) != Pawn) continue;
        int c = sideOf(board[s]), f = s % 8 + 1, r = c ? 7 - s / 8 : s / 8;
        ++pawnFiles[c][f];
        most[c][f] = std::max(most[c][f], r);
        least[c][f] = std::min(least[c][f], r);
    }
    for (int s = 0; s < 64; ++s) {
        int8_t p = board[s];
        if (!p) continue;
        int c = sideOf(p), kind = kindOf(p), f = s % 8, r = c ? 7 - s / 8 : s / 8;
        int centre = 6 - (abs(2 * f - 7) + abs(2 * r - 7)) / 2 + 1;     // 0 in the corner, 6 in the middle
        int m = kValue[kind], e = m;
        auto reach = [&](int first, int last) {
            int n = 0;
            for (int d = first; d < last; ++d)
                for (int i = 0; i < 7 && T.ray[s][d][i] >= 0; ++i) { ++n; if (board[T.ray[s][d][i]]) break; }
            return n;
        };
        switch (kind) {
        case Pawn: {
            m += (f == 3 || f == 4) ? (r == 1 ? -18 : r >= 3 ? 16 : 6) : (f == 2 || f == 5) && r == 3 ? 5 : 0;
            if (r > 1 && (f < 2 || f > 5)) m -= 5;
            e += r * 5;
            int file = f + 1;
            if (pawnFiles[c][file] > 1) { m -= 7; e -= 10; }
            if (!pawnFiles[c][file - 1] && !pawnFiles[c][file + 1]) { m -= 10; e -= 12; }
            // Passed: no enemy pawn ahead on this or the next files.
            bool passed = true;
            for (int g = file - 1; g <= file + 1; ++g) if (pawnFiles[!c][g] && 7 - least[!c][g] > r) passed = false;
            if (passed) {
                int guard = std::max(abs(king[!c] % 8 - f), abs(king[!c] / 8 - (c ? 0 : 7)));
                m += 4 * r * r / 2;
                e += 7 * r * r / 2 + (guard > 7 - r ? 6 * r : 0);
            }
            break;
        }
        case Knight:
            m += centre * 7 - 22 - (r == 0 ? 8 : 0);
            e += centre * 5 - 16;
            phase += 1;
            break;
        case Bishop: {
            int n = reach(4, 8);
            m += n * 4 - 22 - (r == 0 ? 8 : 0);
            e += n * 4 - 20;
            if (++bishops[c] == 2) { m += 25; e += 40; }
            phase += 1;
            break;
        }
        case Rook: {
            int n = reach(0, 4);
            m += n * 2 - 12 + (pawnFiles[c][f + 1] ? 0 : pawnFiles[!c][f + 1] ? 10 : 20) + (r == 6 ? 12 : 0);
            e += n * 3 - 18 + (r == 6 ? 18 : 0);
            phase += 2;
            break;
        }
        case Queen:
            m += (r == 0 ? 4 : r > 1 && number < 9 ? -14 : 0);
            e += centre * 5;
            phase += 4;
            break;
        case King: {
            int shelter = 0;
            for (int g = std::max(f, 1); g <= std::min(f + 2, 8); ++g)
                shelter += pawnFiles[c][g] ? (least[c][g] <= 2 ? 11 : 3) : -16;
            m += shelter - r * 24 + (f > 5 || f < 3 ? 18 : -10);
            e += centre * 8 - 24;
            break;
        }
        }
        middle += c ? -m : m;
        end += c ? -e : e;
    }
    // Against a bare king, or nearly: drive it to the edge and bring the other king up.
    int worth[2] = {};
    for (int8_t p : board) worth[sideOf(p)] += kindOf(p) < King ? kValue[kindOf(p)] : 0;
    for (int c = 0; c < 2; ++c) {
        if (worth[!c] > 330 || worth[c] - worth[!c] < 400) continue;
        int f = king[!c] % 8, r = king[!c] / 8;
        int edge = (abs(2 * f - 7) + abs(2 * r - 7)) / 2 - 1;
        int apart = std::max(abs(f - king[c] % 8), abs(r - king[c] / 8));
        int bonus = edge * 14 + (7 - apart) * 9;
        end += c ? -bonus : bonus;
    }
    phase = std::min(phase, 24);
    int score = (middle * phase + end * (24 - phase)) / 24;
    return (side ? -score : score) + 8;
}

// MARK: Search

Searcher::Searcher(int hashBits) : table(size_t(1) << hashBits) { memset(history_, 0, sizeof history_); }

void Searcher::order(const Position &p, Move *moves, int *scores, int count, const Move &first, int ply) const {
    for (int i = 0; i < count; ++i) {
        const Move &m = moves[i];
        int victim = kindOf(p.board[m.to]);
        if (m == first) scores[i] = 1 << 30;
        else if (victim || m.promotion)
            scores[i] = (1 << 24) + kValue[victim] * 16 - kValue[kindOf(p.board[m.from])] + (m.promotion == Queen ? 9000 : m.promotion ? -(1 << 25) : 0);
        else if (m == killers[ply][0]) scores[i] = 1 << 22;
        else if (m == killers[ply][1]) scores[i] = 1 << 21;
        else scores[i] = history_[p.side][m.from][m.to];
    }
}

namespace {
/// Brings the best remaining move to `i`.
void pick(Move *moves, int *scores, int i, int count) {
    int best = i;
    for (int j = i + 1; j < count; ++j) if (scores[j] > scores[best]) best = j;
    std::swap(moves[i], moves[best]);
    std::swap(scores[i], scores[best]);
}
}

int Searcher::quiesce(Position &p, int ply, int alpha, int beta) {
    ++nodes;
    int stand = p.evaluate();
    if (stand >= beta || ply >= 60) return stand;
    int best = stand;
    alpha = std::max(alpha, stand);
    Move moves[256];
    int scores[256], count;
    p.generate(moves, count, true);
    order(p, moves, scores, count, Move(), ply);
    Undo u;
    for (int i = 0; i < count; ++i) {
        pick(moves, scores, i, count);
        const Move m = moves[i];
        int victim = kindOf(p.board[m.to]), mover = kindOf(p.board[m.from]);
        if (stand + kValue[victim] + (m.promotion ? 850 : 0) + 180 < alpha) continue;
        if (!p.make(m, u)) continue;
        // Skip captures that simply lose the capturing piece.
        if (kValue[mover] > kValue[victim] && !m.promotion && p.exchange(m.to, p.side) > kValue[victim]) {
            p.unmake(m, u);
            continue;
        }
        int score = -quiesce(p, ply + 1, -beta, -alpha);
        p.unmake(m, u);
        if (score > best) best = score;
        if (score > alpha) alpha = score;
        if (alpha >= beta) break;
    }
    return best;
}

int Searcher::search(Position &p, int depth, int ply, int alpha, int beta, bool allowNull, Line *line) {
    if (line) line->count = 0;
    if (p.clock >= 100 || p.insufficientMaterial() || p.repetitions() > 1) return 0;
    bool check = p.inCheck();
    if (check && ply < 40) ++depth;
    if (depth <= 0 || ply >= 60) return quiesce(p, ply, alpha, beta);
    ++nodes;
    if (stopped()) return alpha;
    bool open = beta - alpha > 1;

    Entry &e = table[p.key & (table.size() - 1)];
    Move first;
    if (e.key == p.key) {
        first = {e.from, e.to, e.promotion};
        int s = e.score;
        if (s > kMateBound) s -= ply; else if (s < -kMateBound) s += ply;
        if (!open && e.depth >= depth && (e.bound == 0 || (e.bound > 0 ? s >= beta : s <= alpha))) return s;
    }

    Undo u;
    if (allowNull && !open && !check && depth >= 3 && p.evaluate() >= beta) {
        bool pieces = false;
        for (int8_t q : p.board) pieces |= q && sideOf(q) == p.side && kindOf(q) > Pawn && kindOf(q) < King;
        if (pieces) {
            p.makeNull(u);
            int s = -search(p, depth - 3, ply + 1, -beta, -beta + 1, false, nullptr);
            p.unmakeNull(u);
            if (stopped()) return alpha;
            if (s >= beta) return s > kMateBound ? beta : s;
        }
    }

    Move moves[256];
    int scores[256], count, legal = 0, best = -kMate, original = alpha;
    p.generate(moves, count, false);
    order(p, moves, scores, count, first, ply);
    Move choice;
    Line child;
    for (int i = 0; i < count; ++i) {
        pick(moves, scores, i, count);
        const Move m = moves[i];
        bool quiet = !p.board[m.to] && !m.promotion;
        if (!p.make(m, u)) continue;
        ++legal;
        int s;
        if (legal == 1) {
            s = -search(p, depth - 1, ply + 1, -beta, -alpha, true, open ? &child : nullptr);
        } else {
            int reduce = depth >= 3 && legal > 4 && quiet && !check && !p.inCheck() ? 1 + (legal > 12 && depth > 4) : 0;
            s = -search(p, depth - 1 - reduce, ply + 1, -alpha - 1, -alpha, true, nullptr);
            if (s > alpha && (reduce || open))
                s = -search(p, depth - 1, ply + 1, -beta, -alpha, true, open ? &child : nullptr);
        }
        p.unmake(m, u);
        if (stopped()) return best > -kMate ? std::max(best, alpha) : alpha;
        if (s > best) { best = s; choice = m; }
        if (s > alpha) {
            alpha = s;
            if (line) {
                line->moves[0] = m;
                line->count = std::min(child.count + 1, 63);
                std::copy(child.moves, child.moves + line->count - 1, line->moves + 1);
            }
        }
        if (alpha >= beta) {
            if (quiet) {
                if (!(killers[ply][0] == m)) { killers[ply][1] = killers[ply][0]; killers[ply][0] = m; }
                int &h = history_[p.side][m.from][m.to];
                h = std::min(h + depth * depth, 1 << 20);
            }
            break;
        }
    }
    if (!legal) return check ? -kMate + ply : 0;
    int stored = best > kMateBound ? best + ply : best < -kMateBound ? best - ply : best;
    e = {p.key, int16_t(stored), choice.from, choice.to, choice.promotion, int8_t(depth),
         int8_t(best >= beta ? 1 : best <= original ? -1 : 0)};
    return best;
}

Analysis Searcher::analyse(Position p, const Limits &limits) {
    Analysis result;
    nodes = 0;
    limit = 1 << 30;        // the first pass always finishes
    for (auto &k : killers) k[0] = k[1] = Move();
    for (auto &a : history_) for (auto &b : a) for (int &h : b) h /= 8;
    Undo u;
    for (const Move &m : p.legalMoves()) {
        Candidate c;
        c.move = m;
        p.make(m, u);
        c.score = -p.evaluate();
        p.unmake(m, u);
        c.byDepth = {c.score};
        c.line = {m};
        result.moves.push_back(std::move(c));
    }
    if (result.moves.empty()) return result;
    for (int depth = 1; depth <= limits.depth; ++depth) {
        std::vector<Candidate> next = result.moves;
        int best = -kMate;
        for (Candidate &c : next) {
            Line line;
            // Exact scores for everything within the window; the rest are only known to be worse.
            int floor = best == -kMate ? -kMate : std::max(std::min(best, 3000) - limits.window, -kMate);
            p.make(c.move, u);
            int s = p.repetitions() > 2 ? 0 : -search(p, depth - 1, 1, -kMate, -floor, true, &line);
            p.unmake(c.move, u);
            if (stopped()) break;
            c.score = std::max(s, floor);
            c.byDepth.push_back(c.score);
            c.line = {c.move};
            c.line.insert(c.line.end(), line.moves, line.moves + line.count);
            best = std::max(best, c.score);
        }
        if (stopped()) break;
        std::stable_sort(next.begin(), next.end(), [](const Candidate &a, const Candidate &b) { return a.score > b.score; });
        result.moves = std::move(next);
        result.depth = depth;
        limit = std::max(limits.nodes, nodes + 1);
        // Don't start a pass that has no chance of finishing.
        if (nodes > limits.nodes / 2) break;
    }
    result.nodes = nodes;
    return result;
}

bool Searcher::outOfTime() {
    if (halted || nodes < nextLook) return halted;
    nextLook = nodes + 2048;
    halted = std::chrono::steady_clock::now() >= deadline || (cancelled && cancelled());
    return halted;
}

Choice Searcher::best(Position p, double seconds, const std::function<bool()> &stop) {
    using Clock = std::chrono::steady_clock;
    Choice choice;
    std::vector<Move> moves = p.legalMoves();
    if (moves.empty()) return choice;
    choice.move = moves[0];
    if (moves.size() == 1) return choice;
    const auto start = Clock::now();
    const auto allowed = std::chrono::duration_cast<Clock::duration>(std::chrono::duration<double>(seconds));
    nodes = 0;
    limit = 1 << 30;
    nextLook = 0;
    halted = false;
    timed = true;
    deadline = start + allowed;
    cancelled = stop;
    for (auto &k : killers) k[0] = k[1] = Move();
    for (auto &a : history_) for (auto &b : a) for (int &h : b) h /= 8;
    Undo u;
    for (int depth = 1; depth < 60 && !stopped(); ++depth) {
        // Expect about the same score as last time, and widen the net if that proves wrong.
        int margin = depth >= 5 && abs(choice.score) < kMateBound ? 35 : 2 * kMate;
        int low = std::max(choice.score - margin, -kMate), high = std::min(choice.score + margin, kMate);
        for (;;) {
            int alpha = low, top = -kMate;
            size_t found = 0;
            for (size_t i = 0; i < moves.size(); ++i) {
                p.make(moves[i], u);
                int s;
                if (i == 0) s = -search(p, depth - 1, 1, -high, -alpha, true, nullptr);
                else {
                    s = -search(p, depth - 1, 1, -alpha - 1, -alpha, true, nullptr);
                    if (s > alpha && s < high && !stopped()) s = -search(p, depth - 1, 1, -high, -alpha, true, nullptr);
                }
                p.unmake(moves[i], u);
                if (stopped()) break;
                if (s > top) { top = s; found = i; }
                if (s > alpha) {
                    alpha = s;
                    // Better than the last depth's answer, so worth having even if time runs out.
                    choice.move = moves[i];
                    choice.score = s;
                    choice.depth = depth;
                }
                if (alpha >= high) break;
            }
            // The likeliest move is looked at first next time.
            std::rotate(moves.begin(), moves.begin() + found, moves.begin() + found + 1);
            if (stopped()) break;
            if (top <= low && low > -kMate) low = -kMate;
            else if (top >= high && high < kMate) high = kMate;
            else break;
        }
        // A forced mate seen to its end, or too little time left to finish another pass.
        if (abs(choice.score) > kMateBound && kMate - abs(choice.score) <= depth) break;
        if (Clock::now() - start > allowed * 6 / 10) break;
    }
    timed = false;
    cancelled = nullptr;
    choice.nodes = nodes;
    return choice;
}

}
