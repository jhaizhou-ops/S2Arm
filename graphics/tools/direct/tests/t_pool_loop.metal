// t_pool_loop.py 的用例：翻译器出的池表查找（GlobalToStorage GetRawLookup 经 SPIRV-Cross、PoolNoInline）两种写法，原样摘自译出的 MSL，只改了函数名、表名与表类型名。
//   look_ps 是收起中间量的（片元），look_cs 是每步一个中间量的（计算着色器带 DebugMode）
#include <metal_stdlib>
#include <metal_atomic>
using namespace metal;
struct Tab
{
    uint _m0[1];
};

static __attribute__((noinline))
int look_ps(thread const int& _6085, thread const int& _6086, device Tab& tab, constant uint& tabBufferSize)
{
    uint _7790 = (tabBufferSize - 0) / 4;
    uint _7792 = max(_7790, 1u) - 1u;
    int _6089 = (_6086 << 11) | int(uint(_6085) >> uint(21));
    uint _7793 = uint(((_6089 & 8191) * 8) + 6);
    float _6091 = as_type<float>(tab._m0[min(_7793, _7792)]);
    int _6093 = as_type<int>(_6091) & 8191;
    int _6095 = _6093;
    if (!(((_6093 != 0) && (int(uint(as_type<int>(_6091)) >> uint(13)) == _6089)) && (uint(_6086) < 256u)))
    {
        int _6097 = 0 + 4096;
        int _6099 = _6097 * 8;
        uint _7796 = uint(_6099 + 1);
        float _6101 = as_type<float>(tab._m0[min(_7796, _7792)]);
        uint _7799 = uint(_6099 + 0);
        int _6103 = ((as_type<uint>(_6101) < uint(_6086)) || ((as_type<int>(_6101) == _6086) && (tab._m0[min(_7799, _7792)] <= uint(_6085)))) ? _6097 : 0;
        int _6105 = _6103 + 2048;
        int _6107 = _6105 * 8;
        uint _7802 = uint(_6107 + 1);
        float _6109 = as_type<float>(tab._m0[min(_7802, _7792)]);
        uint _7805 = uint(_6107 + 0);
        int _6111 = ((as_type<uint>(_6109) < uint(_6086)) || ((as_type<int>(_6109) == _6086) && (tab._m0[min(_7805, _7792)] <= uint(_6085)))) ? _6105 : _6103;
        int _6113 = _6111 + 1024;
        int _6115 = _6113 * 8;
        uint _7808 = uint(_6115 + 1);
        float _6117 = as_type<float>(tab._m0[min(_7808, _7792)]);
        uint _7811 = uint(_6115 + 0);
        int _6119 = ((as_type<uint>(_6117) < uint(_6086)) || ((as_type<int>(_6117) == _6086) && (tab._m0[min(_7811, _7792)] <= uint(_6085)))) ? _6113 : _6111;
        int _6121 = _6119 + 512;
        int _6123 = _6121 * 8;
        uint _7814 = uint(_6123 + 1);
        float _6125 = as_type<float>(tab._m0[min(_7814, _7792)]);
        uint _7817 = uint(_6123 + 0);
        int _6127 = ((as_type<uint>(_6125) < uint(_6086)) || ((as_type<int>(_6125) == _6086) && (tab._m0[min(_7817, _7792)] <= uint(_6085)))) ? _6121 : _6119;
        int _6129 = _6127 + 256;
        int _6131 = _6129 * 8;
        uint _7820 = uint(_6131 + 1);
        float _6133 = as_type<float>(tab._m0[min(_7820, _7792)]);
        uint _7823 = uint(_6131 + 0);
        int _6135 = ((as_type<uint>(_6133) < uint(_6086)) || ((as_type<int>(_6133) == _6086) && (tab._m0[min(_7823, _7792)] <= uint(_6085)))) ? _6129 : _6127;
        int _6137 = _6135 + 128;
        int _6139 = _6137 * 8;
        uint _7826 = uint(_6139 + 1);
        float _6141 = as_type<float>(tab._m0[min(_7826, _7792)]);
        uint _7829 = uint(_6139 + 0);
        int _6143 = ((as_type<uint>(_6141) < uint(_6086)) || ((as_type<int>(_6141) == _6086) && (tab._m0[min(_7829, _7792)] <= uint(_6085)))) ? _6137 : _6135;
        int _6145 = _6143 + 64;
        int _6147 = _6145 * 8;
        uint _7832 = uint(_6147 + 1);
        float _6149 = as_type<float>(tab._m0[min(_7832, _7792)]);
        uint _7835 = uint(_6147 + 0);
        int _6151 = ((as_type<uint>(_6149) < uint(_6086)) || ((as_type<int>(_6149) == _6086) && (tab._m0[min(_7835, _7792)] <= uint(_6085)))) ? _6145 : _6143;
        int _6153 = _6151 + 32;
        int _6155 = _6153 * 8;
        uint _7838 = uint(_6155 + 1);
        float _6157 = as_type<float>(tab._m0[min(_7838, _7792)]);
        uint _7841 = uint(_6155 + 0);
        int _6159 = ((as_type<uint>(_6157) < uint(_6086)) || ((as_type<int>(_6157) == _6086) && (tab._m0[min(_7841, _7792)] <= uint(_6085)))) ? _6153 : _6151;
        int _6161 = _6159 + 16;
        int _6163 = _6161 * 8;
        uint _7844 = uint(_6163 + 1);
        float _6165 = as_type<float>(tab._m0[min(_7844, _7792)]);
        uint _7847 = uint(_6163 + 0);
        int _6167 = ((as_type<uint>(_6165) < uint(_6086)) || ((as_type<int>(_6165) == _6086) && (tab._m0[min(_7847, _7792)] <= uint(_6085)))) ? _6161 : _6159;
        int _6169 = _6167 + 8;
        int _6171 = _6169 * 8;
        uint _7850 = uint(_6171 + 1);
        float _6173 = as_type<float>(tab._m0[min(_7850, _7792)]);
        uint _7853 = uint(_6171 + 0);
        int _6175 = ((as_type<uint>(_6173) < uint(_6086)) || ((as_type<int>(_6173) == _6086) && (tab._m0[min(_7853, _7792)] <= uint(_6085)))) ? _6169 : _6167;
        int _6177 = _6175 + 4;
        int _6179 = _6177 * 8;
        uint _7856 = uint(_6179 + 1);
        float _6181 = as_type<float>(tab._m0[min(_7856, _7792)]);
        uint _7859 = uint(_6179 + 0);
        int _6183 = ((as_type<uint>(_6181) < uint(_6086)) || ((as_type<int>(_6181) == _6086) && (tab._m0[min(_7859, _7792)] <= uint(_6085)))) ? _6177 : _6175;
        int _6185 = _6183 + 2;
        int _6187 = _6185 * 8;
        uint _7862 = uint(_6187 + 1);
        float _6189 = as_type<float>(tab._m0[min(_7862, _7792)]);
        uint _7865 = uint(_6187 + 0);
        int _6191 = ((as_type<uint>(_6189) < uint(_6086)) || ((as_type<int>(_6189) == _6086) && (tab._m0[min(_7865, _7792)] <= uint(_6085)))) ? _6185 : _6183;
        int _6193 = _6191 + 1;
        int _6195 = _6193 * 8;
        uint _7868 = uint(_6195 + 1);
        float _6197 = as_type<float>(tab._m0[min(_7868, _7792)]);
        uint _7871 = uint(_6195 + 0);
        _6095 = ((as_type<uint>(_6197) < uint(_6086)) || ((as_type<int>(_6197) == _6086) && (tab._m0[min(_7871, _7792)] <= uint(_6085)))) ? _6193 : _6191;
    }
    int _6199 = _6095 * 8;
    uint _7874 = uint(_6199 + 3);
    float _6201 = as_type<float>(tab._m0[min(_7874, _7792)]);
    uint _7877 = uint(_6199 + 2);
    if (!((uint(_6086) < as_type<uint>(_6201)) || ((_6086 == as_type<int>(_6201)) && (uint(_6085) < tab._m0[min(_7877, _7792)]))))
    {
        uint _7880 = uint(_6199 + 5);
        float _6203 = as_type<float>(tab._m0[min(_7880, _7792)]);
        uint _7883 = uint(_6199 + 2);
        uint _7886 = uint(_6199 + 0);
        uint _7889 = uint(_6199 + 3);
        uint _7892 = uint(_6199 + 1);
        uint _7895 = uint(_6199 + 4);
        if (((int(tab._m0[min(_7883, _7792)]) == int(tab._m0[min(_7886, _7792)])) && (int(tab._m0[min(_7889, _7792)]) == int(tab._m0[min(_7892, _7792)]))) && ((uint(_6086) < as_type<uint>(_6203)) || ((_6086 == as_type<int>(_6203)) && (uint(_6085) < tab._m0[min(_7895, _7792)]))))
        {
            uint _7898 = uint(_6199 + 7);
            float _6205 = as_type<float>(tab._m0[min(_7898, _7792)]);
            if (!(as_type<int>(_6205) == 0))
            {
                int _6207 = as_type<int>(_6205) - 1;
                uint _7901 = uint(0 + 4);
                int _6209 = int(tab._m0[min(_7901, _7792)]) + (int(uint(_6207) >> uint(5)) << 2);
                uint _7904 = uint(0 + 5);
                uint _7907 = uint(0 + 4);
                int _6211 = int(tab._m0[min(_7904, _7792)]) + int(uint(_6209) < tab._m0[min(_7907, _7792)]);
                int _6213 = 1 << (_6207 & 31);
                uint _6778 = *(reinterpret_cast<device uint*>(as_type<ulong>(uint2(uint(_6209), uint(_6211)))));
                if (!((int(_6778) & _6213) != 0))
                {
                    uint _6796 = atomic_fetch_or_explicit((device atomic_uint*)(reinterpret_cast<device uint*>(as_type<ulong>(uint2(uint(_6209), uint(_6211))))), uint(_6213), memory_order_relaxed);
                    uint _6215 = _6796;
                }
            }
        }
        return -1;
    }
    uint _7910 = uint(_6199 + 7);
    float _6217 = as_type<float>(tab._m0[min(_7910, _7792)]);
    if (!(as_type<int>(_6217) == 0))
    {
        int _6219 = as_type<int>(_6217) - 1;
        uint _7913 = uint(0 + 4);
        int _6221 = int(tab._m0[min(_7913, _7792)]) + (int(uint(_6219) >> uint(5)) << 2);
        uint _7916 = uint(0 + 5);
        uint _7919 = uint(0 + 4);
        int _6223 = int(tab._m0[min(_7916, _7792)]) + int(uint(_6221) < tab._m0[min(_7919, _7792)]);
        int _6225 = 1 << (_6219 & 31);
        uint _6844 = *(reinterpret_cast<device uint*>(as_type<ulong>(uint2(uint(_6221), uint(_6223)))));
        if (!((int(_6844) & _6225) != 0))
        {
            uint _6860 = atomic_fetch_or_explicit((device atomic_uint*)(reinterpret_cast<device uint*>(as_type<ulong>(uint2(uint(_6221), uint(_6223))))), uint(_6225), memory_order_relaxed);
            uint _6227 = _6860;
        }
    }
    return _6095;
}

static __attribute__((noinline))
int look_cs(thread const int& _10607, thread const int& _10608, device Tab& tab, constant uint& tabBufferSize)
{
    uint _13232 = (tabBufferSize - 0) / 4;
    uint _13234 = max(_13232, 1u) - 1u;
    int _10611 = _10608 << 11;
    uint _10613 = uint(int(uint(_10607) >> uint(21)));
    int _10615 = _10611 | int(_10613);
    int _10617 = _10615 & 8191;
    int _10619 = _10617 * 8;
    int _10621 = _10619 + 6;
    uint _13235 = uint(_10621);
    float _10623 = as_type<float>(tab._m0[min(_13235, _13234)]);
    int _10625 = as_type<int>(_10623) & 8191;
    bool _10627 = _10625 != 0;
    uint _10629 = uint(int(uint(as_type<int>(_10623)) >> uint(13)));
    bool _10631 = int(_10629) == _10615;
    bool _10633 = _10627 && _10631;
    bool _10635 = uint(_10608) < 256u;
    bool _10637 = _10633 && _10635;
    int _10639 = _10625;
    if (!_10637)
    {
        int _10641 = 0 + 4096;
        int _10643 = _10641 * 8;
        int _10645 = _10643 + 1;
        uint _13238 = uint(_10645);
        float _10647 = as_type<float>(tab._m0[min(_13238, _13234)]);
        int _10649 = _10643 + 0;
        uint _13241 = uint(_10649);
        float _10651 = as_type<float>(tab._m0[min(_13241, _13234)]);
        bool _10653 = as_type<uint>(_10647) < uint(_10608);
        bool _10655 = as_type<int>(_10647) == _10608;
        bool _10657 = as_type<uint>(_10651) <= uint(_10607);
        bool _10659 = _10655 && _10657;
        bool _10661 = _10653 || _10659;
        int _10663 = _10661 ? _10641 : 0;
        int _10665 = _10663 + 2048;
        int _10667 = _10665 * 8;
        int _10669 = _10667 + 1;
        uint _13244 = uint(_10669);
        float _10671 = as_type<float>(tab._m0[min(_13244, _13234)]);
        int _10673 = _10667 + 0;
        uint _13247 = uint(_10673);
        float _10675 = as_type<float>(tab._m0[min(_13247, _13234)]);
        bool _10677 = as_type<uint>(_10671) < uint(_10608);
        bool _10679 = as_type<int>(_10671) == _10608;
        bool _10681 = as_type<uint>(_10675) <= uint(_10607);
        bool _10683 = _10679 && _10681;
        bool _10685 = _10677 || _10683;
        int _10687 = _10685 ? _10665 : _10663;
        int _10689 = _10687 + 1024;
        int _10691 = _10689 * 8;
        int _10693 = _10691 + 1;
        uint _13250 = uint(_10693);
        float _10695 = as_type<float>(tab._m0[min(_13250, _13234)]);
        int _10697 = _10691 + 0;
        uint _13253 = uint(_10697);
        float _10699 = as_type<float>(tab._m0[min(_13253, _13234)]);
        bool _10701 = as_type<uint>(_10695) < uint(_10608);
        bool _10703 = as_type<int>(_10695) == _10608;
        bool _10705 = as_type<uint>(_10699) <= uint(_10607);
        bool _10707 = _10703 && _10705;
        bool _10709 = _10701 || _10707;
        int _10711 = _10709 ? _10689 : _10687;
        int _10713 = _10711 + 512;
        int _10715 = _10713 * 8;
        int _10717 = _10715 + 1;
        uint _13256 = uint(_10717);
        float _10719 = as_type<float>(tab._m0[min(_13256, _13234)]);
        int _10721 = _10715 + 0;
        uint _13259 = uint(_10721);
        float _10723 = as_type<float>(tab._m0[min(_13259, _13234)]);
        bool _10725 = as_type<uint>(_10719) < uint(_10608);
        bool _10727 = as_type<int>(_10719) == _10608;
        bool _10729 = as_type<uint>(_10723) <= uint(_10607);
        bool _10731 = _10727 && _10729;
        bool _10733 = _10725 || _10731;
        int _10735 = _10733 ? _10713 : _10711;
        int _10737 = _10735 + 256;
        int _10739 = _10737 * 8;
        int _10741 = _10739 + 1;
        uint _13262 = uint(_10741);
        float _10743 = as_type<float>(tab._m0[min(_13262, _13234)]);
        int _10745 = _10739 + 0;
        uint _13265 = uint(_10745);
        float _10747 = as_type<float>(tab._m0[min(_13265, _13234)]);
        bool _10749 = as_type<uint>(_10743) < uint(_10608);
        bool _10751 = as_type<int>(_10743) == _10608;
        bool _10753 = as_type<uint>(_10747) <= uint(_10607);
        bool _10755 = _10751 && _10753;
        bool _10757 = _10749 || _10755;
        int _10759 = _10757 ? _10737 : _10735;
        int _10761 = _10759 + 128;
        int _10763 = _10761 * 8;
        int _10765 = _10763 + 1;
        uint _13268 = uint(_10765);
        float _10767 = as_type<float>(tab._m0[min(_13268, _13234)]);
        int _10769 = _10763 + 0;
        uint _13271 = uint(_10769);
        float _10771 = as_type<float>(tab._m0[min(_13271, _13234)]);
        bool _10773 = as_type<uint>(_10767) < uint(_10608);
        bool _10775 = as_type<int>(_10767) == _10608;
        bool _10777 = as_type<uint>(_10771) <= uint(_10607);
        bool _10779 = _10775 && _10777;
        bool _10781 = _10773 || _10779;
        int _10783 = _10781 ? _10761 : _10759;
        int _10785 = _10783 + 64;
        int _10787 = _10785 * 8;
        int _10789 = _10787 + 1;
        uint _13274 = uint(_10789);
        float _10791 = as_type<float>(tab._m0[min(_13274, _13234)]);
        int _10793 = _10787 + 0;
        uint _13277 = uint(_10793);
        float _10795 = as_type<float>(tab._m0[min(_13277, _13234)]);
        bool _10797 = as_type<uint>(_10791) < uint(_10608);
        bool _10799 = as_type<int>(_10791) == _10608;
        bool _10801 = as_type<uint>(_10795) <= uint(_10607);
        bool _10803 = _10799 && _10801;
        bool _10805 = _10797 || _10803;
        int _10807 = _10805 ? _10785 : _10783;
        int _10809 = _10807 + 32;
        int _10811 = _10809 * 8;
        int _10813 = _10811 + 1;
        uint _13280 = uint(_10813);
        float _10815 = as_type<float>(tab._m0[min(_13280, _13234)]);
        int _10817 = _10811 + 0;
        uint _13283 = uint(_10817);
        float _10819 = as_type<float>(tab._m0[min(_13283, _13234)]);
        bool _10821 = as_type<uint>(_10815) < uint(_10608);
        bool _10823 = as_type<int>(_10815) == _10608;
        bool _10825 = as_type<uint>(_10819) <= uint(_10607);
        bool _10827 = _10823 && _10825;
        bool _10829 = _10821 || _10827;
        int _10831 = _10829 ? _10809 : _10807;
        int _10833 = _10831 + 16;
        int _10835 = _10833 * 8;
        int _10837 = _10835 + 1;
        uint _13286 = uint(_10837);
        float _10839 = as_type<float>(tab._m0[min(_13286, _13234)]);
        int _10841 = _10835 + 0;
        uint _13289 = uint(_10841);
        float _10843 = as_type<float>(tab._m0[min(_13289, _13234)]);
        bool _10845 = as_type<uint>(_10839) < uint(_10608);
        bool _10847 = as_type<int>(_10839) == _10608;
        bool _10849 = as_type<uint>(_10843) <= uint(_10607);
        bool _10851 = _10847 && _10849;
        bool _10853 = _10845 || _10851;
        int _10855 = _10853 ? _10833 : _10831;
        int _10857 = _10855 + 8;
        int _10859 = _10857 * 8;
        int _10861 = _10859 + 1;
        uint _13292 = uint(_10861);
        float _10863 = as_type<float>(tab._m0[min(_13292, _13234)]);
        int _10865 = _10859 + 0;
        uint _13295 = uint(_10865);
        float _10867 = as_type<float>(tab._m0[min(_13295, _13234)]);
        bool _10869 = as_type<uint>(_10863) < uint(_10608);
        bool _10871 = as_type<int>(_10863) == _10608;
        bool _10873 = as_type<uint>(_10867) <= uint(_10607);
        bool _10875 = _10871 && _10873;
        bool _10877 = _10869 || _10875;
        int _10879 = _10877 ? _10857 : _10855;
        int _10881 = _10879 + 4;
        int _10883 = _10881 * 8;
        int _10885 = _10883 + 1;
        uint _13298 = uint(_10885);
        float _10887 = as_type<float>(tab._m0[min(_13298, _13234)]);
        int _10889 = _10883 + 0;
        uint _13301 = uint(_10889);
        float _10891 = as_type<float>(tab._m0[min(_13301, _13234)]);
        bool _10893 = as_type<uint>(_10887) < uint(_10608);
        bool _10895 = as_type<int>(_10887) == _10608;
        bool _10897 = as_type<uint>(_10891) <= uint(_10607);
        bool _10899 = _10895 && _10897;
        bool _10901 = _10893 || _10899;
        int _10903 = _10901 ? _10881 : _10879;
        int _10905 = _10903 + 2;
        int _10907 = _10905 * 8;
        int _10909 = _10907 + 1;
        uint _13304 = uint(_10909);
        float _10911 = as_type<float>(tab._m0[min(_13304, _13234)]);
        int _10913 = _10907 + 0;
        uint _13307 = uint(_10913);
        float _10915 = as_type<float>(tab._m0[min(_13307, _13234)]);
        bool _10917 = as_type<uint>(_10911) < uint(_10608);
        bool _10919 = as_type<int>(_10911) == _10608;
        bool _10921 = as_type<uint>(_10915) <= uint(_10607);
        bool _10923 = _10919 && _10921;
        bool _10925 = _10917 || _10923;
        int _10927 = _10925 ? _10905 : _10903;
        int _10929 = _10927 + 1;
        int _10931 = _10929 * 8;
        int _10933 = _10931 + 1;
        uint _13310 = uint(_10933);
        float _10935 = as_type<float>(tab._m0[min(_13310, _13234)]);
        int _10937 = _10931 + 0;
        uint _13313 = uint(_10937);
        float _10939 = as_type<float>(tab._m0[min(_13313, _13234)]);
        bool _10941 = as_type<uint>(_10935) < uint(_10608);
        bool _10943 = as_type<int>(_10935) == _10608;
        bool _10945 = as_type<uint>(_10939) <= uint(_10607);
        bool _10947 = _10943 && _10945;
        bool _10949 = _10941 || _10947;
        int _10951 = _10949 ? _10929 : _10927;
        _10639 = _10951;
    }
    int _10953 = _10639 * 8;
    int _10955 = _10953 + 3;
    uint _13316 = uint(_10955);
    float _10957 = as_type<float>(tab._m0[min(_13316, _13234)]);
    int _10959 = _10953 + 2;
    uint _13319 = uint(_10959);
    float _10961 = as_type<float>(tab._m0[min(_13319, _13234)]);
    bool _10963 = uint(_10608) < as_type<uint>(_10957);
    bool _10965 = _10608 == as_type<int>(_10957);
    bool _10967 = uint(_10607) < as_type<uint>(_10961);
    bool _10969 = _10965 && _10967;
    bool _10971 = _10963 || _10969;
    if (!_10971)
    {
        int _10973 = _10953 + 2;
        uint _13322 = uint(_10973);
        float _10975 = as_type<float>(tab._m0[min(_13322, _13234)]);
        int _10977 = _10953 + 0;
        uint _13325 = uint(_10977);
        float _10979 = as_type<float>(tab._m0[min(_13325, _13234)]);
        bool _10981 = as_type<int>(_10975) == as_type<int>(_10979);
        int _10983 = _10953 + 3;
        uint _13328 = uint(_10983);
        float _10985 = as_type<float>(tab._m0[min(_13328, _13234)]);
        int _10987 = _10953 + 1;
        uint _13331 = uint(_10987);
        float _10989 = as_type<float>(tab._m0[min(_13331, _13234)]);
        bool _10991 = as_type<int>(_10985) == as_type<int>(_10989);
        bool _10993 = _10981 && _10991;
        int _10995 = _10953 + 5;
        uint _13334 = uint(_10995);
        float _10997 = as_type<float>(tab._m0[min(_13334, _13234)]);
        int _10999 = _10953 + 4;
        uint _13337 = uint(_10999);
        float _11001 = as_type<float>(tab._m0[min(_13337, _13234)]);
        bool _11003 = uint(_10608) < as_type<uint>(_10997);
        bool _11005 = _10608 == as_type<int>(_10997);
        bool _11007 = uint(_10607) < as_type<uint>(_11001);
        bool _11009 = _11005 && _11007;
        bool _11011 = _11003 || _11009;
        bool _11013 = _10993 && _11011;
        if (_11013)
        {
            int _11015 = _10953 + 7;
            uint _13340 = uint(_11015);
            float _11017 = as_type<float>(tab._m0[min(_13340, _13234)]);
            bool _11019 = as_type<int>(_11017) == 0;
            if (!_11019)
            {
                int _11021 = as_type<int>(_11017) - 1;
                int _11023 = 0 + 4;
                uint _13343 = uint(_11023);
                float _11025 = as_type<float>(tab._m0[min(_13343, _13234)]);
                uint _11027 = uint(int(uint(_11021) >> uint(5)));
                int _11029 = int(_11027) << 2;
                int _11031 = as_type<int>(_11025) + _11029;
                int _11033 = 0 + 5;
                uint _13346 = uint(_11033);
                float _11035 = as_type<float>(tab._m0[min(_13346, _13234)]);
                int _11037 = 0 + 4;
                uint _13349 = uint(_11037);
                float _11039 = as_type<float>(tab._m0[min(_13349, _13234)]);
                bool _11041 = uint(_11031) < as_type<uint>(_11039);
                int _11043 = int(_11041);
                int _11045 = as_type<int>(_11035) + _11043;
                int _11047 = _11021 & 31;
                int _11049 = 1 << _11047;
                uint _11852 = *(reinterpret_cast<device uint*>(as_type<ulong>(uint2(uint(_11031), uint(_11045)))));
                float _11051 = as_type<float>(_11852);
                int _11053 = as_type<int>(_11051) & _11049;
                bool _11055 = _11053 != 0;
                if (!_11055)
                {
                    uint _11874 = atomic_fetch_or_explicit((device atomic_uint*)(reinterpret_cast<device uint*>(as_type<ulong>(uint2(uint(_11031), uint(_11045))))), uint(_11049), memory_order_relaxed);
                    uint _11057 = _11874;
                }
            }
        }
        return -1;
    }
    int _11059 = _10953 + 7;
    uint _13352 = uint(_11059);
    float _11061 = as_type<float>(tab._m0[min(_13352, _13234)]);
    bool _11063 = as_type<int>(_11061) == 0;
    if (!_11063)
    {
        int _11065 = as_type<int>(_11061) - 1;
        int _11067 = 0 + 4;
        uint _13355 = uint(_11067);
        float _11069 = as_type<float>(tab._m0[min(_13355, _13234)]);
        uint _11071 = uint(int(uint(_11065) >> uint(5)));
        int _11073 = int(_11071) << 2;
        int _11075 = as_type<int>(_11069) + _11073;
        int _11077 = 0 + 5;
        uint _13358 = uint(_11077);
        float _11079 = as_type<float>(tab._m0[min(_13358, _13234)]);
        int _11081 = 0 + 4;
        uint _13361 = uint(_11081);
        float _11083 = as_type<float>(tab._m0[min(_13361, _13234)]);
        bool _11085 = uint(_11075) < as_type<uint>(_11083);
        int _11087 = int(_11085);
        int _11089 = as_type<int>(_11079) + _11087;
        int _11091 = _11065 & 31;
        int _11093 = 1 << _11091;
        uint _11941 = *(reinterpret_cast<device uint*>(as_type<ulong>(uint2(uint(_11075), uint(_11089)))));
        float _11095 = as_type<float>(_11941);
        int _11097 = as_type<int>(_11095) & _11093;
        bool _11099 = _11097 != 0;
        if (!_11099)
        {
            uint _11961 = atomic_fetch_or_explicit((device atomic_uint*)(reinterpret_cast<device uint*>(as_type<ulong>(uint2(uint(_11075), uint(_11089))))), uint(_11093), memory_order_relaxed);
            uint _11101 = _11961;
        }
    }
    return _10639;
}
