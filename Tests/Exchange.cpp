#include "../Desktop/One.hpp"
#include <cassert>
#include <iostream>
using namespace std::string_literals;
int main(int, char** argv) {
    std::filesystem::path root(argv[1]);
    one::Library lib(root / "portable", root / "sync");
    lib.syncNow();
    auto n = *lib.note("BBAAAAAA-AAAA-4AAA-8AAA-AAAAAAAAAAAA");
    if (std::string(argv[2]) == "start") {
        assert(n.text == "Garden\0\n 🌱 äö"s);
        lib.save(n.id, "From portable\n\0 Å🌱"s, n.revision);
        lib.syncNow();
    } else {
        assert(n.text == "From Swift" && lib.search().size() == 2);
        auto other = lib.search("portable").at(0);
        assert(other.id == other.revision && lib.history(other.id).size() == 2);
        std::cout << "C++ read both branches, with matching main and fork identities.\n";
    }
}
