#pragma once

#include <array>
#include <chrono>
#include <cstdint>
#include <functional>
#include <string>
#include <vector>

/// A small, fast search for standard chess, written for this app. It scores every legal move
/// (not only the best), and remembers how each move looked at every depth on the way, which is
/// what lets FunDirector tell a natural mistake from a senseless one.
namespace fun {

enum Kind : int8_t { None, Pawn, Knight, Bishop, Rook, Queen, King };

constexpr int kMate = 30000;
constexpr int kMateBound = 29000;

struct Move {
    uint8_t from = 0, to = 0;       // 0...63, a1 = 0, h8 = 63
    int8_t promotion = None;
    bool operator==(const Move &o) const { return from == o.from && to == o.to && promotion == o.promotion; }
    bool valid() const { return from != to; }
    std::string text() const;       // e2e4, e7e8q
};

struct Undo {
    int8_t captured, castling, enPassant, clock;
    uint64_t key;
};

class Position {
public:
    Position();                     // the starting position
    bool setFEN(const std::string &fen);
    std::string fen() const;

    std::vector<Move> legalMoves();
    /// Plays a legal move given as text; false (and unchanged) if it isn't one.
    bool play(const std::string &text);
    bool inCheck() const { return attacked(king[side], !side); }
    bool insufficientMaterial() const;
    /// Times the current position has occurred, counting now.
    int repetitions() const;
    uint64_t perft(int depth);

    /// What side `by` nets, in centipawns, by starting captures on `square`; 0 if it shouldn't.
    int exchange(int square, int by) const;
    int evaluate() const;           // centipawns for the side to move
    bool attacked(int square, int by) const;

    // Used by the search.
    void generate(std::vector<Move> &out, bool capturesOnly) const;
    void generate(Move *out, int &count, bool capturesOnly) const;
    bool make(const Move &move, Undo &undo);    // false (and unmade) if it leaves the king hanging
    void unmake(const Move &move, const Undo &undo);
    void makeNull(Undo &undo);
    void unmakeNull(const Undo &undo);

    std::array<int8_t, 64> board;   // kind, negative for Black
    int side = 0;                   // 0 White, 1 Black
    int8_t castling = 0;            // 1 K, 2 Q, 4 k, 8 q
    int8_t enPassant = -1;
    int8_t clock = 0;
    int number = 1;
    int king[2] = {4, 60};
    uint64_t key = 0;
    std::vector<uint64_t> history;  // keys of earlier positions

private:
    int leastAttacker(int square, int by, const std::array<int8_t, 64> &occupied) const;
    uint64_t computeKey() const;
};

struct Candidate {
    Move move;
    int score = 0;                  // centipawns for the side to move, clipped `window` below the best
    std::vector<int> byDepth;       // [0] is the board right after the move, before any reply
    std::vector<Move> line;         // starting with `move`
};

struct Limits {
    int depth = 7;
    int nodes = 400000;
    int window = 700;               // moves this far below the best aren't scored exactly
};

struct Analysis {
    std::vector<Candidate> moves;   // best first
    int depth = 0;
    int nodes = 0;
};

/// The single best move, for playing at full strength.
struct Choice {
    Move move;
    int score = 0;                  // centipawns for the side to move
    int depth = 0;                  // last depth begun with a usable answer
    int nodes = 0;
};

/// Keeps its hash table between calls, so looking at a move's replies after scoring it is cheap.
class Searcher {
public:
    explicit Searcher(int hashBits = 17);
    Analysis analyse(Position position, const Limits &limits);
    /// Looks for the best move alone, as deep as `seconds` allow. `cancelled` is asked often and
    /// ends the search early.
    Choice best(Position position, double seconds, const std::function<bool()> &cancelled = nullptr);

private:
    struct Entry { uint64_t key; int16_t score; uint8_t from, to; int8_t promotion, depth, bound; };
    struct Line { Move moves[64]; int count = 0; };

    int search(Position &p, int depth, int ply, int alpha, int beta, bool allowNull, Line *line);
    int quiesce(Position &p, int ply, int alpha, int beta);
    void order(const Position &p, Move *moves, int *scores, int count, const Move &first, int ply) const;
    bool stopped() { return nodes >= limit || (timed && outOfTime()); }
    bool outOfTime();

    std::vector<Entry> table;
    int history_[2][64][64];
    Move killers[64][2];
    int nodes = 0, limit = 0;
    // Only while `best` runs.
    bool timed = false, halted = false;
    int nextLook = 0;
    std::chrono::steady_clock::time_point deadline;
    std::function<bool()> cancelled;
};

}
