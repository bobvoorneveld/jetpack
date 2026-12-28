#pragma once
#include <optional>
#include <cstdint>
#include <string_view>

namespace gps {
struct Fix {
    unsigned satellites = 0;
    std::optional<double> altitude_m;
    std::optional<double> speed_kmh;
    std::optional<double> course_deg;
    bool valid = false;
    double latitude = 0, longitude = 0;
};

class Parser {
public:
    static bool validFrame(std::string_view line) { return checkedFrame(line); }

    bool feed(std::string_view line, std::uint32_t now) {
        if (!checkedFrame(line)) return false;
        Fields fields{};
        unsigned count = split(line, fields);
        const bool motion = fields[0] == "$GPRMC" || fields[0] == "$GNRMC";
        if (!motion && fields[0] != "$GNGGA" && fields[0] != "$GPGGA") return false;
        if (count < (motion ? 10u : 15u)) return false;
        if (motion && fields[2] == "V") {
            fix_ = {};
            return true;
        }
        if (motion && (fields[2] != "A" || (!fields[12].empty() &&
            (fields[12].size() != 1 || View("ADFRP").find(fields[12]) == View::npos)))) return false;
        if (!motion && (fields[6].size() != 1 || View("012345").find(fields[6]) == View::npos)) return false;
        Fix next = read(now);
        if (!motion) {
            double satellites;
            if (!number(fields[7], satellites) || satellites > 99 || fields[7].size() > 2) return false;
            next.satellites = static_cast<unsigned>(satellites);
            if (fields[6] == "0") {
                fix_ = {};
                gga_ms_ = now;
                fix_.satellites = next.satellites;
                return true;
            }
        }
        unsigned i = motion ? 3 : 2;
        if (!coordinate(fields[i], fields[i + 1], 2, next.latitude) ||
            !coordinate(fields[i + 2], fields[i + 3], 3, next.longitude)) return false;
        if (motion ? !parseMotion(fields, next) : !parseAltitude(fields, next)) return false;
        (motion ? rmc_ms_ : gga_ms_) = now;
        position_ms_ = now;
        next.valid = true;
        fix_ = next;
        return true;
    }

    Fix read(std::uint32_t now) {
        constexpr std::uint32_t timeout = 2000;
        if (now - position_ms_ >= timeout && fix_.valid) fix_ = {};
        if (now - gga_ms_ >= timeout) {
            fix_.satellites = 0;
            fix_.altitude_m.reset();
        }
        if (now - rmc_ms_ >= timeout) {
            fix_.speed_kmh.reset();
            fix_.course_deg.reset();
        }
        return fix_;
    }

private:
    using View = std::string_view;
    std::uint32_t position_ms_ = 0, gga_ms_ = 0, rmc_ms_ = 0;
    Fix fix_;

    using Fields = View[20];

    static bool checkedFrame(View& line) {
        if (!line.empty() && line.back() == '\n') line.remove_suffix(1);
        if (!line.empty() && line.back() == '\r') line.remove_suffix(1);
        if (line.size() < 4 || line.size() > 80 || line.front() != '$' || line.find('*') != line.size() - 3) return false;
        unsigned sum = 0;
        for (unsigned char c : line.substr(1, line.size() - 4)) {
            if (c < 32 || c > 126 || c == '$') return false;
            sum ^= c;
        }
        constexpr View hex = "0123456789ABCDEF";
        if (line[line.size() - 2] != hex[sum >> 4] || line.back() != hex[sum & 15]) return false;
        return true;
    }

    static unsigned split(View line, Fields& fields) {
        unsigned count = 0;
        View body = line.substr(0, line.find('*'));
        while (true) {
            if (count == sizeof(fields) / sizeof(fields[0])) return 0;
            auto end = body.find(',');
            fields[count++] = body.substr(0, end);
            if (end == View::npos) break;
            body.remove_prefix(end + 1);
        }
        return count;
    }

    static bool parseMotion(const Fields& fields, Fix& next) {
        double knots = 0;
        next.speed_kmh.reset();
        if (!fields[7].empty()) {
            if (!number(fields[7], knots) || knots >= 1000) return false;
            next.speed_kmh = knots * 1.852;
        }
        next.course_deg.reset();
        if (!fields[8].empty()) {
            double course;
            if (!number(fields[8], course) || course >= 360) return false;
            if (knots >= 1) next.course_deg = course;
        }
        return true;
    }

    static bool parseAltitude(const Fields& fields, Fix& next) {
        next.altitude_m.reset();

        if (!fields[9].empty()) {
            View height = fields[9];
            bool negative = height.front() == '-';
            if (negative) height.remove_prefix(1);
            double meters;
            if (fields[10] != "M" || !number(height, meters)) return false;
            if (meters > (negative ? 1000 : 20000)) return false;
            next.altitude_m = negative ? -meters : meters;
        }

        return true;
    }

    static bool number(View text, double& value) {
        if (text.empty() || text.front() == '.' || text.back() == '.') return false;
        double scale = 0;
        value = 0;
        for (char c : text) {
            if (c == '.' && !scale) { scale = 1; continue; }
            if (c < '0' || c > '9') return false;
            value = value * 10 + (c - '0');
            if (scale) scale *= 10;
        }
        if (scale) value /= scale;
        return true;
    }

    static bool coordinate(View text, View side, unsigned width, double& result) {
        bool latitude = width == 2;
        if (latitude ? (side != "N" && side != "S") : (side != "E" && side != "W")) return false;
        if (text.substr(0, text.find('.')).size() != width + 2) return false;
        double degrees, minutes;
        if (text.size() < width + 2 || !number(text.substr(0, width), degrees) ||
            !number(text.substr(width), minutes)) return false;
        double limit = latitude ? 90 : 180;
        if (minutes >= 60 || degrees > limit || (degrees == limit && minutes != 0)) return false;
        result = degrees + minutes / 60;
        if (side == "S" || side == "W") result = -result;
        return true;
    }
};
} // namespace gps