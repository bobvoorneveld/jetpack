#include <iostream>
#include <string>
#include <string_view>

#define CHECK(x) do { if (!(x)) { std::cerr << __func__ << ": " #x " failed\n"; return false; } } while (false)

std::string frame(std::string body) {
    unsigned sum = 0;
    for (unsigned char c : body) sum ^= c;
    const char* hex = "0123456789ABCDEF";
    return "$" + body + "*" + hex[sum >> 4] + hex[sum & 15] + "\r\n";
}

#include "../gps.hpp"

const std::string gga = "GNGGA,120000,1230.000,S,04215.000,W,1,09,1.0,-12.5,M,0,M,,";
const std::string rmc = "GPRMC,120000,A,1230.000,S,04215.000,W,10.0,45.5,010100,,,A";

std::string replace(std::string text, std::string from, std::string to) {
    text.replace(text.find(from), from.size(), to);
    return text;
}

bool fixture() {
    CHECK(frame("AA") == "$AA*00\r\n");
    return true;
}

bool position() {
    gps::Parser p;
    CHECK(!p.read(0).valid);
    CHECK(p.feed(frame(gga), 10));
    auto f = p.read(10);
    CHECK(f.valid && f.latitude == -12.5 && f.longitude == -42.25);
    return true;
}

bool satellites() {
    gps::Parser p;
    CHECK(p.feed(frame(gga), 1));
    CHECK(p.read(1).satellites == 9);
    return true;
}

bool altitude() {
    gps::Parser p;
    CHECK(p.feed(frame(gga), 1));
    CHECK(p.read(1).altitude_m == -12.5);
    return true;
}

bool motion() {
    gps::Parser p;
    CHECK(p.feed(frame(gga), 1));
    CHECK(p.feed(frame(rmc), 2));
    auto f = p.read(2);
    CHECK(f.valid && f.speed_kmh == 18.52 && f.satellites == 9 && f.altitude_m == -12.5);
    return true;
}

bool course() {
    gps::Parser p;
    CHECK(p.feed(frame(rmc), 2));
    CHECK(p.read(2).course_deg == 45.5);
    return true;
}

bool stationary() {
    gps::Parser p;
    CHECK(p.feed(frame(rmc), 2));
    CHECK(p.feed(frame(replace(rmc, "10.0,", "0.2,")), 3));
    CHECK(!p.read(3).course_deg);
    return true;
}

bool loss() {
    gps::Parser p;
    CHECK(p.feed(frame(gga), 1));
    CHECK(p.feed(frame(rmc), 2));
    CHECK(p.feed(frame(replace(gga, ",1,09", ",0,03")), 3));
    auto f = p.read(3);
    CHECK(!f.valid && f.satellites == 3 && !f.speed_kmh && !f.altitude_m && !f.course_deg);
    return true;
}

bool void_status() {
    gps::Parser p;
    CHECK(p.feed(frame(rmc), 1));
    CHECK(p.feed(frame("GNRMC,120001,V,,,,,,,010100,,,N"), 2));
    CHECK(!p.read(2).valid && !p.read(2).speed_kmh);
    return true;
}

bool expiry() {
    gps::Parser p;
    CHECK(p.feed(frame(gga), 100));
    CHECK(p.feed(frame(rmc), 1100));
    CHECK(p.read(2099).satellites == 9);
    auto f = p.read(2100);
    CHECK(f.valid && f.speed_kmh && !f.altitude_m && !f.satellites);
    CHECK(!p.read(3100).valid && !p.read(3100).course_deg);
    CHECK(p.feed(frame(gga), 3200));
    CHECK(!p.read(3200).speed_kmh);
    return true;
}

bool checksum() {
    gps::Parser p;
    CHECK(p.feed(frame(gga), 0));
    CHECK(!p.feed(replace(frame(rmc), "45.5", "45.6"), 1999));
    CHECK(!p.feed("$" + rmc, 1999));
    CHECK(!p.feed("$" + rmc + "*GG", 1999));
    CHECK(!p.feed(frame(rmc) + "junk", 1999));
    CHECK(!p.read(2000).valid);
    return true;
}

bool bounded_frame() {
    gps::Parser p;
    CHECK(!p.feed(frame(gga + std::string(100, 'x')), 1));
    CHECK(!p.feed(frame(gga + "\n"), 1));
    CHECK(!p.feed(frame("GNGGA,120000,1230.000,S,04215.000,W,1,09"), 1));
    CHECK(!p.read(1).valid);
    return true;
}

bool coordinates() {
    gps::Parser p;
    for (auto lat : {"9000.001", "1260.000", "123.000", "1.23", "12001", "1230x"})
        CHECK(!p.feed(frame(replace(gga, "1230.000", lat)), 1));
    CHECK(!p.feed(frame(replace(gga, "04215", "18001")), 1));
    CHECK(!p.feed(frame(replace(rmc, ",W,", ",N,")), 1));
    CHECK(p.feed(frame("GPGGA,120000,9000,N,18000,E,1,12,1,0,M,0,M,,"), 2));
    CHECK(p.read(2).latitude == 90 && p.read(2).longitude == 180);
    return true;
}

bool status() {
    gps::Parser p;
    CHECK(!p.feed(frame(replace(gga, ",1,09", ",6,09")), 1));
    CHECK(!p.feed(frame(replace(gga, ",1,09", ",X,09")), 1));
    CHECK(!p.feed(frame(replace(rmc, ",A,", ",?,")), 1));
    CHECK(!p.feed(frame(replace(rmc, ",,,A", ",,,N")), 1));
    CHECK(!p.read(1).valid);
    return true;
}

bool measurement_limits() {
    gps::Parser p;
    CHECK(!p.feed(frame(replace(rmc, "45.5", "360")), 1));
    CHECK(!p.feed(frame(replace(rmc, "10.0,", "1000,")), 1));
    CHECK(!p.feed(frame(replace(rmc, "10.0,", "-1,")), 1));
    CHECK(!p.feed(frame(replace(gga, "-12.5", "20001")), 1));
    CHECK(!p.feed(frame(replace(gga, "-12.5", "-1001")), 1));
    CHECK(!p.feed(frame(replace(gga, "09", "100")), 1));
    CHECK(!p.feed(frame(replace(gga, "-12.5", "NaN")), 1));
    CHECK(!p.feed(frame(replace(gga, "-12.5,M", "12,F")), 1));
    return true;
}

bool missing_motion() {
    gps::Parser p;
    CHECK(p.feed(frame(rmc), 0));
    CHECK(p.feed(frame(replace(rmc, "10.0,45.5", ",")), 1));
    auto f = p.read(1);
    CHECK(f.valid && !f.speed_kmh && !f.course_deg);
    return true;
}

bool rollover() {
    gps::Parser p;
    CHECK(p.feed(frame(rmc), UINT32_MAX - 999));
    CHECK(p.feed(frame(gga), 0));
    CHECK(p.read(999).course_deg == 45.5);
    CHECK(!p.read(1000).speed_kmh && p.read(1000).valid);
    CHECK(!p.read(2000).valid);
    return true;
}

int main(int argc, char** argv) {
    int count = 0;
#define RUN(test) if (argc == 1 || std::string_view(argv[1]) == #test) { if (!test()) return 1; ++count; }
    RUN(fixture)
    RUN(position)
    RUN(satellites)
    RUN(altitude)
    RUN(motion)
    RUN(course)
    RUN(stationary)
    RUN(loss)
    RUN(void_status)
    RUN(expiry)
    RUN(checksum)
    RUN(bounded_frame)
    RUN(coordinates)
    RUN(status)
    RUN(measurement_limits)
    RUN(missing_motion)
    RUN(rollover)
    std::cout << count << " passed\n";
    return count ? 0 : 2;
}
