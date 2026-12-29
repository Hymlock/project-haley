#include "../android/native-chat/vision_output.h"
#include <cassert>
int main() {
    assert(haley::vision_budget(2048, 800) >= 130);
    assert(haley::vision_budget(2048, 2041) == 7);
    assert(haley::vision_budget(2048, 2050) == 0);
    assert(haley::partial_vision("").empty());
    assert(haley::partial_vision("blue\xf0\x9f") == "The picture description was cut short. blue");
    assert(haley::partial_vision("caf\xc3\xa9") == "The picture description was cut short. caf\xc3\xa9");
}
