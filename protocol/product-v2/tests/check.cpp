#include "product/companion_protocol.hpp"
#include <iostream>
#include <cassert>
int main() {
  CompanionProtocol state;
  std::string json;
  uint64_t t=10;
  for (auto instance: {"mac","win"}) {
    for (auto seq:{1,3,4}) {
      assert(std::getline(std::cin,json));
      assert(state.apply(json,t++)==CompanionMessageResult::snapshot);
      const auto& v=state.snapshot();
      assert(v.instance_id==instance && v.sequence==seq);
      assert(v.title=="测试 \"A\"" && v.cwd=="C:\\work");
      if(seq==3){
        assert(state.queue(CodexAction::approve,t++,41));
        assert(!state.queue(CodexAction::interrupt,t++,42));
        assert(state.poll(t++).target==3);
        assert(state.poll(t++).id==41);
      }
      if(seq==4)assert(std::string_view(state.outcome())=="DONE");
    }
    std::cout<<instance<<" snapshot, escaping, gap, busy, replay, receipt OK\n";
  }
}
