// MinGW-w64 compatibility shim for Flutter's C++ client wrapper headers.
//
// flutter/event_channel.h does `std::cerr << error->error_details` where
// error_details is a `std::unique_ptr<T>`. MSVC's STL provides a non-standard
// `operator<<(ostream&, const unique_ptr<T>&)` extension; libstdc++ does not.
// Providing an ADL-findable overload in namespace flutter makes the header
// compile unchanged with MinGW-w64.
#pragma once
#include <flutter/encodable_value.h>

#include <memory>
#include <ostream>

namespace flutter {

inline std::ostream& operator<<(std::ostream& os,
                                const std::unique_ptr<EncodableValue>& value) {
  return os << (value ? "(error)" : "(null)");
}

}  // namespace flutter
