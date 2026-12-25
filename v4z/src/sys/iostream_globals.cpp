// v4z/src/sys/iostream_globals.cpp — Global std::cout / std::cerr / std::clog / std::cin objects.
#include <iostream>
namespace std {
ostream cout(stdout);
ostream cerr(stderr);
ostream clog(stderr);
istream cin(stdin);
}
