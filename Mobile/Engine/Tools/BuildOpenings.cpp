// Turns the public-domain (CC0) opening list from github.com/lichess-org/chess-openings into
// Openings.json. Not part of the app.
//
//   ./build-openings.sh <folder holding a.tsv ... e.tsv>
//
// Each line keeps its name, a style, its moves in e2e4 form and this app's own verdict on the
// final position, so the opponent never picks a line that is simply bad for its side.
#include "../FunSearch.h"

#include <algorithm>
#include <atomic>
#include <cstdio>
#include <cstring>
#include <fstream>
#include <map>
#include <sstream>
#include <thread>

struct Line { std::string name, family, style, moves; int plies = 0, score = 0; fun::Position end; };

static const std::map<std::string, std::string> kFamilies = {
    {"Italian Game", "classic"}, {"Ruy Lopez", "classic"}, {"Four Knights Game", "classic"}, {"Three Knights Opening", "classic"},
    {"Scotch Game", "classic"}, {"Bishop's Opening", "classic"}, {"Vienna Game", "classic"}, {"Petrov's Defense", "classic"},
    {"Philidor Defense", "classic"}, {"Center Game", "classic"}, {"Queen's Gambit Declined", "classic"},
    {"Queen's Gambit Accepted", "classic"}, {"Queen's Pawn Game", "classic"}, {"London System", "classic"},
    {"Colle System", "classic"}, {"Slav Defense", "classic"}, {"Caro-Kann Defense", "classic"}, {"Scandinavian Defense", "classic"},
    {"Ponziani Opening", "classic"},
    {"King's Gambit Accepted", "lively"}, {"King's Gambit Declined", "lively"}, {"King's Gambit", "lively"},
    {"Vienna Gambit", "lively"}, {"Danish Gambit", "lively"}, {"Danish Gambit Accepted", "lively"},
    {"Blackmar-Diemer Gambit", "lively"}, {"Blackmar-Diemer Gambit Accepted", "lively"},
    {"Blackmar-Diemer Gambit Declined", "lively"}, {"Benko Gambit", "lively"}, {"Benko Gambit Accepted", "lively"},
    {"Latvian Gambit", "lively"}, {"Latvian Gambit Accepted", "lively"}, {"Elephant Gambit", "lively"},
    {"Trompowsky Attack", "lively"}, {"Richter-Veresov Attack", "lively"}, {"Torre Attack", "lively"},
    {"Rapport-Jobava System", "lively"}, {"King's Indian Attack", "lively"},
    {"Sicilian Defense", "wide"}, {"French Defense", "wide"}, {"King's Indian Defense", "wide"}, {"Nimzo-Indian Defense", "wide"},
    {"Queen's Indian Defense", "wide"}, {"Grünfeld Defense", "wide"}, {"Dutch Defense", "wide"}, {"Benoni Defense", "wide"},
    {"Semi-Slav Defense", "wide"}, {"English Opening", "wide"}, {"Réti Opening", "wide"}, {"Zukertort Opening", "wide"},
    {"Catalan Opening", "wide"}, {"Alekhine Defense", "wide"}, {"Pirc Defense", "wide"}, {"Modern Defense", "wide"},
    {"Bogo-Indian Defense", "wide"}, {"Indian Defense", "wide"}, {"Old Indian Defense", "wide"}, {"Bird Opening", "wide"},
    {"Nimzo-Larsen Attack", "wide"}, {"Tarrasch Defense", "wide"}, {"Nimzowitsch Defense", "wide"}, {"Owen Defense", "wide"},
};

/// Plays one move written as Nf3, exd5, O-O, e8=Q; returns it as g1f3.
static bool playWritten(fun::Position &p, std::string san, std::string &out) {
    while (!san.empty() && strchr("+#!?", san.back())) san.pop_back();
    int promotion = 0, kind = fun::Pawn;
    std::vector<fun::Move> legal = p.legalMoves(), found;
    if (san == "O-O" || san == "O-O-O") {
        int from = p.king[p.side], to = from + (san.size() == 3 ? 2 : -2);
        for (auto &m : legal) if (m.from == from && m.to == to) found.push_back(m);
    } else {
        size_t equals = san.find('=');
        if (equals != std::string::npos) { promotion = int(strchr("PNBRQ", san[equals + 1]) - "PNBRQ") + 1; san.resize(equals); }
        if (const char *k = strchr("NBRQK", san[0])) { kind = int(k - "NBRQK") + 2; san.erase(0, 1); }
        san.erase(std::remove(san.begin(), san.end(), 'x'), san.end());
        if (san.size() < 2) return false;
        int to = san[san.size() - 2] - 'a' + 8 * (san.back() - '1');
        std::string hint = san.substr(0, san.size() - 2);
        for (auto &m : legal) {
            if (m.to != to || abs(p.board[m.from]) != kind || m.promotion != promotion) continue;
            bool fits = true;
            for (char c : hint) fits &= c >= 'a' ? m.from % 8 == c - 'a' : m.from / 8 == c - '1';
            if (fits) found.push_back(m);
        }
    }
    if (found.size() != 1) return false;
    out = found[0].text();
    return p.play(out);
}

static std::string quoted(const std::string &s) {
    std::string out = "\"";
    for (char c : s) { if (c == '"' || c == '\\') out += '\\'; out += c; }
    return out + '"';
}

int main(int argc, char **argv) {
    if (argc != 3) { fprintf(stderr, "usage: BuildOpenings <tsv folder> <Openings.json>\n"); return 2; }
    std::vector<Line> lines;
    int unread = 0;
    for (char volume = 'a'; volume <= 'e'; ++volume) {
        std::ifstream file(std::string(argv[1]) + "/" + volume + ".tsv");
        if (!file) { fprintf(stderr, "missing %c.tsv\n", volume); return 1; }
        std::string row;
        std::getline(file, row);
        while (std::getline(file, row)) {
            size_t a = row.find('\t'), b = row.find('\t', a + 1);
            if (a == std::string::npos || b == std::string::npos) continue;
            Line line;
            line.name = row.substr(a + 1, b - a - 1);
            line.family = line.name.substr(0, line.name.find(':'));
            line.family = line.family.substr(0, line.family.find(", with"));
            auto style = kFamilies.find(line.family);
            if (style == kFamilies.end()) continue;
            line.style = style->second;
            // A gambit inside a quiet family is still a gambit.
            std::string detail = line.name.size() > line.family.size() ? line.name.substr(line.family.size()) : "";
            if (detail.find("Gambit") != std::string::npos || detail.find("Attack") != std::string::npos) line.style = "lively";
            std::istringstream text(row.substr(b + 1));
            std::string token, move;
            bool good = true;
            while (good && text >> token) {
                if (token == "*" || isdigit(token[0])) continue;
                good = playWritten(line.end, token, move);
                line.moves += (line.moves.empty() ? "" : " ") + move;
                ++line.plies;
            }
            if (!good) { ++unread; continue; }
            if (line.plies >= 2) lines.push_back(std::move(line));
        }
    }
    std::atomic<size_t> next{0};
    std::vector<std::thread> workers;
    for (unsigned i = 0; i < std::max(2u, std::thread::hardware_concurrency() - 2); ++i)
        workers.emplace_back([&] {
            fun::Searcher searcher(16);
            fun::Limits limits;
            limits.nodes = 60000;
            for (size_t n; (n = next++) < lines.size();) {
                auto analysis = searcher.analyse(lines[n].end, limits);
                if (!analysis.moves.empty()) lines[n].score = analysis.moves[0].score * (lines[n].end.side ? -1 : 1);
            }
        });
    for (auto &w : workers) w.join();
    std::ofstream out(argv[2]);
    out << "[\n";
    size_t kept = 0;
    for (auto &l : lines) {
        if (abs(l.score) > 160) continue;      // a trap for one side, not an opening
        out << (kept++ ? ",\n" : "") << "{\"name\":" << quoted(l.name) << ",\"family\":" << quoted(l.family)
            << ",\"style\":\"" << l.style << "\",\"score\":" << l.score << ",\"moves\":\"" << l.moves << "\"}";
    }
    out << "\n]\n";
    printf("%zu lines kept of %zu; %d could not be read\n", kept, lines.size(), unread);
    return unread != 0;
}
