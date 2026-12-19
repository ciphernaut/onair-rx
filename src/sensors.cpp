// SPDX-License-Identifier: GPL-3.0-or-later
// onair-rx: one OnAir receiver on IQ from stdin. Based on OnAir by Kristijonas Adomaitis - https://on-air.dev
//
// sensors: OnAir's Sub-GHz sensors mode (SensorsReceiver: rtl_433's pulse detector, slicers and device decoders, vendored in
// OnAir) on one band of 250 kHz or more. One line per decoded message, the members rtl_433 gives it, with:
//   - temperature_F rewritten as temperature_C (a decoder gives whichever unit its sensor sends);
//   - rssi and snr, the level of the package the message came from, dB, as rtl_433's -M level names them.
// --flex adds a decoder in rtl_433's flex syntax, --no-decoder leaves one of rtl_433's out by its protocol number.
#include "rx.h"
#include "dect2/sensors/sensors_rx.h"
#include "dect2/sensors/sensors_tel.h"
#include <cstdio>
#include <cstdlib>

namespace onair_rx {

using namespace dect2;

namespace {

// a decoded message with its temperature_F, if any, as temperature_C
std::string celsius(const std::string& js) {
    static const std::string k = "\"temperature_F\"";
    const size_t at = js.find(k);
    if (at == std::string::npos) return js;
    size_t v = at + k.size();
    while (v < js.size() && (js[v] == ' ' || js[v] == ':')) v++;
    char* end = nullptr;
    const double f = strtod(js.c_str() + v, &end);
    if (end == js.c_str() + v) return js;
    char c[32];
    snprintf(c, sizeof c, "%.3f", (f - 32) / 1.8);
    return js.substr(0, at) + "\"temperature_C\":" + c + js.substr((size_t)(end - js.c_str()));
}

} // namespace

int runSensors(const Options& o, IqInput& in, Output& out) {
    SensorsReceiver rx;
    for (const std::string& s : o.flex)
        if (const std::string why = SensorsReceiver::checkFlexSpec(s); !why.empty()) {
            fprintf(stderr, "onair-rx: bad --flex %s: %s\n", s.c_str(), why.c_str());
            return 2;
        }
    for (const unsigned n : o.noDecoder) {
        bool known = false;
        for (const SensorProtocolInfo& p : SensorsReceiver::protocols()) known = known || p.num == n;
        if (!known) { fprintf(stderr, "onair-rx: bad --no-decoder %u (no such decoder)\n", n); return 2; }
        rx.setProtocolEnabled(n, false);
    }
    rx.setCustomDecoders(o.flex);
    if (o.freq > 0) rx.setCenterHz(o.freq);
    rx.configure(o.rate);
    if (!rx.ready()) {
        fprintf(stderr, "onair-rx: %.0f Hz is too low for sensors (at least %.0f Hz)\n", o.rate, sensorsTuning().minSampleRate);
        return 2;
    }

    std::vector<std::string> pending;
    rx.setJsonCallback([&pending](const std::string& js) { pending.push_back(js); });   // called from feed(), on this thread
    uint64_t messages = 0;
    SensorsTelemetry tel;
    auto emit = [&] {
        if (pending.empty()) return;
        const bool have = rx.telemetry(tel, 0);
        for (const std::string& js : pending) {
            std::string l = celsius(js);
            if (have)
                for (const SensorDevice& d : tel.devices)
                    if (d.json == js && !l.empty() && l.back() == '}') {
                        char lev[64];
                        snprintf(lev, sizeof lev, ",\"rssi\":%.1f,\"snr\":%.1f}", d.rssiDb, d.snrDb);
                        l.replace(l.size() - 1, 1, lev);
                        break;
                    }
            out.line(l);
            messages++;
        }
        pending.clear();
    };

    std::vector<cf32> iq(1 << 14);
    for (size_t n; (n = in.read(iq)) > 0;) {
        rx.feed(iq.data(), n);
        emit();
    }
    rx.flush();   // the package the end of input leaves open
    emit();
    fprintf(stderr, "onair-rx: sensors: %llu messages\n", (unsigned long long)messages);
    return 0;
}

} // namespace onair_rx
