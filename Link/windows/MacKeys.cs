namespace ClipDeck.Link {
 public static class MacKeys {
  static readonly int[] Letters={0,11,8,2,14,3,5,4,34,38,40,37,46,45,31,35,12,15,1,17,32,9,13,7,16,6};
  static readonly int[] Digits={29,18,19,20,21,23,22,26,28,25};
  static readonly int[] Functions={122,120,99,118,96,97,98,100,101,109,103};
  public static int Map(int v,long bits) {
   if(v>=65&&v<=90)return Letters[v-65];
   if(v>=48&&v<=57)return Digits[v-48];
   if(v>=112&&v<=122)return Functions[v-112];
   bool extended=(bits&(1L<<24))!=0;
   switch(v) {
    case 8:return 51; case 9:return 48; case 13:return extended?76:36; case 27:return 53; case 32:return 49;
    case 16:return ((bits>>16)&255)==54?60:56;
    case 17:return extended?62:59;
    case 18:return extended?61:58;
    case 0xa0:return 56; case 0xa1:return 60;
    case 0xa2:return 59; case 0xa3:return 62;
    case 0xa4:return 58; case 0xa5:return 61;
    // The Windows shell normally reserves the Windows key. Use Insert for Command.
    case 45:return 55;
    case 33:return 116; case 34:return 121; case 35:return 119; case 36:return 115;
    case 37:return 123; case 38:return 126; case 39:return 124; case 40:return 125; case 46:return 117;
    case 186:return 41; case 187:return 24; case 188:return 43; case 189:return 27;
    case 190:return 47; case 191:return 44; case 192:return 50; case 219:return 33;
    case 220:return 42; case 221:return 30; case 222:return 39; case 226:return 10;
    default:return -1;
   }
  }
 }
}
