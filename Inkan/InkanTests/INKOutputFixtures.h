// INKOutputFixtures.h — outputs for the wallet of the published 25-word test
// seed, and transactions that spend them. Printed by
// Scripts/make-output-fixtures.cpp. They exist on no chain, so they are worth
// nothing.
//
// (3,7) is subaddress 7 of account 3. With its table of 50 x 200 subaddresses a
// wallet that has received nothing yet knows (0,200) but not (0,201), and
// (50,0) but not (51,0). The table grows with what the wallet receives.
#import <Foundation/Foundation.h>

/// The key images of kINKGoodOutputsUR's outputs, worked out without a table.
static NSString *const kINKGoodKeyImages[] = {
    @"c3b7d14e85ead42fe7f1e320e39010793b89d207fb4cd05cf014e85a3d0e68a0",
    @"22fed4e47b93fac04c02c220475752b292d6f053ef3fc582f0be1ad4cd4b0fdd",
    @"1c6b53f78864dfcd112d34a4423cda247b9b2a0c95286a50956091b03451921a",
};

/// 1 XMR on (0,0), 2 XMR on (3,7) and 3 XMR on (0,150).
static NSString *const kINKGoodOutputsUR =
    @"ur:xmr-output/hkadlkgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaavwidemwnzchtjptsiemumyylas"
    @"ckglqztkcxpfidurkpfhhppfvleniofevygtosjptehgsfbzkshlvapardkkrkaomwgymdoshhrnntgwtiflkshf"
    @"wtbasaktptdpwzlyckgedafltkhfgtbgiyhydwhncaioqzcnkewtaxlkreltsamdemknuynezerhlypreewppkfp"
    @"hkhltsecfxtlytclchimfnessntastoeryjtonpsbamkbdihattbmywlylmslogwhgcegadaiyiafxdwehiettwy"
    @"cwykluguzmostdsteoimjyoeiapmkkladlheadtkbdndmyfecxksenfrkptprlurhybnwtmuwljypmfzynfdntot"
    @"fhnljoaomeglneloryuoswdnwyjzemhfrtjymseoeniekteypsrhprgrbactrojykegdcsttroioosztgwldaydr"
    @"wdpagowycfftbeiydawyktqdhyaxjkfdtnvyayhypadewfprmtmtgtmspduoyatisbkkwemnckeownosolbebbcl"
    @"ktzcfzmhcplggwjelrrkbsidcndngtbdkbihvejssrgskektoelkdasazmiyldursfgyyndppfdiwklspaamimox"
    @"sbmobzpfhypmmngddwmefzcxjnknsseteclnutsbihadbzvwwpcsfnnefdnlwmatveaoencwhpjlhestjtgucpfd"
    @"pdnybbuylnasbdytfzbdpaioeytk";

/// The same in the format of older hot wallets.
static NSString *const kINKGoodOutputsOldFormatUR =
    @"ur:xmr-output/hkaxjegtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaalyfnhnjoiautletocftycamuwn"
    @"sfdiwpkppynetoknbsghinpalecknbdetykbashkgyfrjkjzlkwzvarfskrdswptbtcydsndfgwetyfhdmnnhtwz"
    @"tlrehedmntmorfmolngdryutvobbnyztdwknnyashkcswdnncppaoemkimdarsyacevoiordlphytbatgwpazmvw"
    @"zmfpaxzmlecmmywkemasvybzaxmttigyhglrwklaaaoefgoebwgrimolkkylchtdltpewyeerhmdsetymhwfhfmn"
    @"tspawpmsjodnbzwefhpkdemnnnmoftcedarkdtesimhhvdnbzmmendolzegrwtcnaxpdmsgadecpyandwnasidjo"
    @"kiwfcwhfganbvtmtrnsfrlplasdacppecxtygwyknnhkeysehskkwmfgrpnlamfwtnihaoidkkehoshpglgldtps"
    @"deimlnjtroctvoehfgjopmntntntwnnthsfetsjscfglfdhkspbwaotdadeylnonjtfnproedsoyldcpnbsaioga"
    @"wffnzcwfpstkfsesdevsuyjylrhhnsjlfylfrhpmmoneuohlcnvtprmndssohstiwkdwjndwqzheetdrguweknio"
    @"srgardbzfnpmhevstnroutwkldfzftbywlknhscwrhmeenfrbaaxmetlsolyssbwdtjomwptfmfeqzgsbtbwenms"
    @"lypfstrfkkfxmnlrssdshpiouyzsqdinleotnsrkfrwplaolplkneygtfyuostmorhhsjzoxfefzrsfrcszopmec"
    @"cfoerklemkasahvdvaadreprpdfzhtjzatwpgwfdzepskofznneogehdimlkfeguqzlgvtgefzieuylfkokpnehk"
    @"tbrslptadmcpfzdliogwrpeofymkhhjncyiabsvwteltpeascwdnykkbsatpmyqdvsgufrvytnvsjsgwsbmeayfx"
    @"lsotvwnswnaezcamrnfmcaflasvaldcheskgmwfmghckhgdwjzzctaweylbsghoybzeelfoladihihynetievdad"
    @"lpmebwcareprjkfmnsvooewfaxgajsbtztasgmrlbymudwpfdkvlchuywedwlftsknfpeedaecltsafyvddndlhs"
    @"dkwsvyjkmtsfndhhrfmooegocsoydkqzcpbwktonatbylpvlbydpfwgshdmnlyasvtnsollddittpsytgwehgaec"
    @"iotytlkpzsrhjzjylpuyfdytdiidkgvwhdgatekgcspyttmseyasutgdbwvaweotrppsnnftgomsyajnsrcmdntp"
    @"mkcabggmlsdrkeetrlrychadutdygysntpurcsaaoslflkihmtdnmkryiagouyflmesanbhnnswziaamflgmkswd"
    @"snztonherhtocysevyuyrshslolubkaeaaahjkfldlftdlotsrldiychinbtjzkgjedleendpluolpkpswmusaga"
    @"ftvsqzpkhftahfkttimwecmduoihcxtondbwmhhelemezcnbssrevoclimnbntfptbhlhgzmtsiegdvemoasmnvy"
    @"voismoytdtmujoasrfdatyqdjnaovddibtsngyzebwlbtdprvywprlpltbideecncljlwdsntitsbdjolnhlrkdk"
    @"nbfwclclbagmgustec";

/// (0,201), (0,0), (3,7).
static NSString *const kINKBadFirstUR =
    @"ur:xmr-output/hkadlkgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaadtpalrdlehkoimglwnbdingacs"
    @"nbhklkidgudnvdwmaxnskepddioyrlpyhngyioynkepaclgmswtsnljtrerlammhpylftproayneaylbkkwpjldk"
    @"ztemynlassyluycyldhtcpbnrdahesidhytdfwmdhntpurdsimkiksnesnatdmcefwbwwtassapmotmdkiltaxry"
    @"wzlkdemhgmlbmtbzhetnsbkiademtbytwysajkbydrfxfyrejlhsiszcimndkomnjnfnndolhynbfdkbuednecdn"
    @"oyrfnesbotishtpeurwmjzemftjyahecvelehseyghkblnettbhfvdstcmcnfrrdjllahpmsuypewnuyfrknzoce"
    @"joswgmqdbwmniyfgcahdhslygmkgolrpvtlbzckbwmghvedrmniyzteyrlqdrtbaceieaoetbbfesbcfeewlbncn"
    @"wdfholykuoaarhaewelefrghpmehhkrnhkwedicacssbkopkvwmsrysfihwninjlwsflfwjlgrhszssnjstkvaes"
    @"frctmhaenseomhwzcffnmtderfaayadrdwgrfwdshssetispjowfpsmdjlnlmtbbzccactprttkprywnetzmndte"
    @"takpgthpynaasnctbdjnqzonfdoxjscwdnhsptfedsahzmbzgomketihzsbzzmehmduoberypfhytdjkwssrdrbw"
    @"ahsktkrnbetkcxeylpbtidjetbcn";

/// (0,0), (0,201), (3,7).
static NSString *const kINKBadMiddleUR =
    @"ur:xmr-output/hkadlkgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaadtvlchsblsskveflkogyswkneh"
    @"betenltepldekgrovdspmybwsbskamlertnsjkkgrnwttkyllycwcwcwgyihbkhenlbatyaaloecdpkncycpkips"
    @"pybwmtynhskghnjnzmgmhfkizmtnmycksnrhsnwyjzctspesvolpcybgdnqzfgjytaryknmnftlstktsmojycefd"
    @"fggwcwmepfktltdtsasnaovdldjylpcpwkmnjyhghelyaxpekkbzhpclonwzuyjlfsjtaetnrfldhpntchvsmwfs"
    @"tlmwcyvwbspfjnzsbbtbhhhlmwbwbaaovdjnuydeiaadbabkglchketpkottyktdhedyayamjkfwknplutprmsbe"
    @"otzcotdkoektckfglfwlmoptkbtkqzfdhkotdnretdtptlnlcmrhqdjtwyfgvtltaanlynrnzmfywezcpegsfzdn"
    @"gtbyftbgaokbdkierogmwemtsomsrdreiawdpffmbnjkaaykzetsuypfasiatdnthytkcefnmskkdindutlpgtfe"
    @"zmdpknuogymwwlclndmwgutewmiyhtjlbtbschfpsgzckgstnlwdhsbwcawdjocnnlgyhhjlwkwzwycknsltflbd"
    @"zsdmjtwebklttywtmwmttllkqdeyfllndrglrpcswkbthlkbjezsaoaevykpvlnyenqzkooxahmkmtonktfmrtgl"
    @"eyhpsgterphheofgmubkfxfxbkbb";

/// (0,0), (3,7), (0,201).
static NSString *const kINKBadLastUR =
    @"ur:xmr-output/hkadlkgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaawyrslbjordjouytebafdbytnad"
    @"tkhpgdgwhsvlsbzmeoimjegrkodmrsmtrplakefptdjelosrrtamtkjtsaolsamwcmvtplmhvskehnvoiymefpde"
    @"sodmmeprlnhtlstessstataxwetigsutaofrwyckpaynmdctgloxgrhgaycyzehniawmrfghztvdwmtltdjsbyva"
    @"bkecjevobdfwzefpqzkbadjejymyiobbsgroptcaspvyzcecrsiscpwfspcycngwfgutoxetztbbzmmnmuylhysf"
    @"lrhthldiaxvwghfgstbbpdaswldnsgfsnbcyditpoljeadtpjpbkgoeegyprswbnoxtiehcwdanyoniorolnrpga"
    @"nnbansehadjpuodrfgjzeewnihaowkvtaxdajeasglvdkbimaxadeoaoksatspqdkbiytaaoghdwgoqzjtutiohk"
    @"lfhhinmdgovowdrfctwnkklfclkbntrymomyzcgahpgejlonbwhprsahsfhgfwrfbbpmbglpwnwzzchyrswkzcid"
    @"gyoncewnoxrfzegwgeihknfhyajydtcxsnmelebdrscpemimstgobabgrdcwpmdinbkgectlwmehdtmefrcspdlp"
    @"ttwfdaryfyoxfrgwmdbgglyneeksvlwfyacnurrhsbadkpbeaotisbgwmnnlcavytsvojyfmhghekgurwkaxfple"
    @"aojkhtfygybkmsfncpbkyapddneo";

/// The same three from a hot wallet that says it has the key images.
static NSString *const kINKBadFirstKnownUR =
    @"ur:xmr-output/hkadlkgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaamojswdrtldvomutygmmesrpkce"
    @"gmtsmntbcendsaglzmnnltrskgfdfprkbzjkkgdaztbeemssfwstgybdctlyythfhlotrskpihieylrtrlqdadwz"
    @"fshsftmkhsbwlksejypttoaabkmtmnlgehtkcwlbfrhhaaeymurkjkrtidytvdcpeycfbsmkndaejevwwkislktb"
    @"hlkipefpgsbschbevdutsaaowkgrbnkbeosodpdlcluyjtutykskjtcngtmejoztstwkecjensbzcsndiepdtptk"
    @"ytnldrvaguqdbenydnvwfztkntmkmygwytcabtprpssacxbzdrlbhyfynntljpzedtwefhpdztsgwlbkhlhthkes"
    @"cyiofzcnksjncyeowmothelkgmcecmylfxsshyeskgaxcffmvepacwltjpfplsylspotbamsgrfdcngmwltsfgty"
    @"koprcmvwswrfrkatsrjykpfmqzpfcppkrtytmwwtktgltbaeskprvswzyattdmkpiafzrepdskwfldgycmgudlgh"
    @"dnamwfvepdgsrpkbwthlssndievtcnmhwdspperebwskwevlsfvouehlrdrdhfembbjzmttbgmbzbzhduojtpfgl"
    @"ryrsvofzbzktaohnknjlhllszolufljpttahvtytcmahgdcxaxatztgersonutmkhhzmwtvwbnlueesopfwszoen"
    @"uepmwyknhemkrnfxjsbtlftdmdft";

/// See above.
static NSString *const kINKBadMiddleKnownUR =
    @"ur:xmr-output/hkadlkgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaasfveisbaykmyhdheltsgkotasf"
    @"mokshfaywloyrnkeolkkhsgeaxhdpmnddnkorfoyroemwfkkguaxpltpmkdegwlbpysbayfddaehhtfmfwemihts"
    @"ihlfjndyvahyoemygtcpbalabywmjzadoyhpmupkdyqdcswkrnzshdbnckhdaessfresnsgroskefrdrjlguqzgu"
    @"lyasnblumsbawewnbeadmwvttabewlpdykjlueylbepyytlunenlmhwlpmsruolpamkgvyleylhhryhyimsgmhah"
    @"ytsnksgotkhlhlttloayrtaosajtstisvdtifxjphdlgaxjkrkfxkitpeneywfaaidlfwecyecwyidptollyfsls"
    @"bzmdverfdyzsdnwmytgsvldwwypkntrowkhktpjygdkgfxsgmofxjzgscefdtlsbcagemkghaozsftrsrdzmlfsb"
    @"hgasgwjzzouthylrdlkbjocfjzvtfzwypawybyhsnegtfhoxzmrntbsteeasecgdtedsmnwfhfwpwnnnwyjzkslu"
    @"idamkivswmgownspcajnhtsnhluoadwnstpsmopksrhhsebakntejzihwthkhshgiebdimjefwnnvyiewpfswsut"
    @"sofwiewnptkgnntkzsttbnyanyuyluaxcsmuckpyvebtatlrwtosyasnytaspdzmcplylbmncmkklskivsmewloe"
    @"urlblnmtzswtdshgskbndieydaim";

/// See above.
static NSString *const kINKBadLastKnownUR =
    @"ur:xmr-output/hkadlkgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaapscshfmhlbhtimctfncphyldmo"
    @"nektlbdllrvtwmadenahmteehlecldykvtguinuyfnamhlzeambzmhlygaykjlkivsenststdtfhtirnssvdjlam"
    @"rsynsbkgvljefdyaselpjeproemwjpntenhtveflldhgwnmdnnckjnbkttiamspftdcxvewnetwftasfhkeniawm"
    @"sneytkjkzmiaiogsdksbyatebgwtpywnghhydpgacmemetzobnaotsnylpcxayhksbjldnotgebbfnfrwmhldpwy"
    @"eydyionlhddlptfslgckeyoejkwmmkktisfmptsroegyttktwkbywfamjsihpaurpkprlgutgolsbswygteefnlu"
    @"vlfrcmnltsksckeosgbydmrkcpdmhdihimstlujkmheerdahmnsgayadsbhlihtdssuraosgrflgasbebytohhro"
    @"pkfhadcfdwpdbkwlfwdtvwrdksdmwfrkcknnatwnpklufsnsmschseyacwcnlgpalagolycmdmgmontdpaprmdhd"
    @"flpdeohgcsastamdhhahsbvlbyjnldsghsaagwtomofytopkmolyametaersmeltbdaabzrfjlqdhdhpwsfhpaia"
    @"ayglrylabwdrmwyatdmtrseygtbtinsefgplvymtteamcwsrvtcmecbnlgtavyttutlgmdlrfzneprimchmwhlrd"
    @"kewkgmvowpzelgimsaaddkhgaemw";

/// (0,0), (3,7), (0,201) in the format of older hot wallets.
static NSString *const kINKBadLastOldFormatUR =
    @"ur:xmr-output/hkaxjegtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaadsseiyututpfcwatpkpywtjopf"
    @"fxstihdlwlwmwzbsamdmbnlomwbtoxcwbbecjkvygturksctpypdvwjoaxmupliytiiernfwsrutoymwgymtvwox"
    @"lpvouedlmwmdcxinonlyrywnhynnztstimfedadwpaketksnprnnlanejnfdhelahsfyylzowedisgoskorockin"
    @"lovygtfhaxvleseolotlsruypswmgymsfsweiojllenbdslrrogumwcxdagrmtmorkhniywzkblkregacxtbasds"
    @"htlyftlgfttnwzcshhrptabbrnceflhfstynssurynzctnkpdatslgkgotdsisgsbyisfpeetoesjkieknnnkgkn"
    @"ghotyloxndtskndwrtkthgntrlsglbmsbdkkhdtlcfpfpehdjzlecpprspwtdeuohtaetoswryemckuoolmdvssg"
    @"pdlycfythhsbcnsgbyeekntyenyttynnqdhlwpryamktemptnnlknllafwvtlfbgamgossryosyalbfdvwbybzdk"
    @"batirhplgwmwlyvtrehktnnnisbzztvtdnlsjlmoutlennhscwptztctwzhppfskbzjylsgodtdlbkbgguimneon"
    @"srhflecklyvywdbztdtdrldkhhahetmocebzbednvwfngmsfyasbbtnedtltndmwrsksotdazoiejscpftbwrlhl"
    @"bzrkdlghlbykoszcdllklgcfdmmusgtylejsbbhpckdpchgagtgtprotpewzbkdebbdslgvwdwkivwoxlpeyaypm"
    @"ltfzidtbmylbfmplaestmtlejzbwdenywtuttepdptvyylmtoyclfgtkwdkgtkjoloaxmtglwmmerslazmesdrwl"
    @"gesfssgtzceoaeoyjnvactvefhchvtbyadbeamretdnswtprzowepdvwlogapydtwejnwkbahpftfrkehyrkhgyl"
    @"dwztpeoygwpavdtepdbameleihdyrlpsdnkkvybdtyutfplslpdwlrhlvaveinkthsdlielbbkfppmflurhebkck"
    @"glswfmhfwdtniacxeyeofdykwlfpisgyzornhdgrihemkkwpguvtfwasisbdaymwpkdnmepamntdtlvewfpmnero"
    @"kochlunnrkdmntfxaspltnbzgrnlamgsgmbzgmwtcsvolputhhjzztyktocxlecfykmyosihbebdaotssbahnljk"
    @"oygsrylpyaswfsuotejoaejnlnrngaptlooeeocthgrdisgeflclkgmhinbwwdcyimbzfmhtykesskdiuofteejn"
    @"fmvtimntrhlujyaxsnkezedylklbbyjsrydimhaofwdiztbbrkuobzmsplpriyihtoiedsaefdwpasrddwbtaxox"
    @"kpgaselrcajsnnaalfptldtdemcstahkvdiyrtrelpmyimgrfwgehliycageieaxqzrthnwmgmrndkqdeckbvoyt"
    @"srzcztsfseclvyureebsihnbgwbybzwtrhhedyenossbjkaadnwkfybbfwiyjntdqdhfplltmseespeehtndfgrf"
    @"cswmcmtnjsfdrhkeaxndhpvamyheytayamfwdlgdsniewdsncstscsmueehtrtsnattstintfpgtwmgacspmeeet"
    @"snfpsodwbnpynnbggd";

/// See above; the hot wallet says it has the key images.
static NSString *const kINKBadLastKnownOldFormatUR =
    @"ur:xmr-output/hkaxjegtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaakbndontdkemesokppygwsbjpnn"
    @"cxoeplrsfdcnfnhyyaynnsynrltbhyjklfwfswjpdkwlknftbzbggalkneaogwdwytwkbafzpflplpiynymscecm"
    @"rsvecylkfwtefmtlcswnldbgkoayvdehutwnptursamhfnaytddsaoihchgmfmjlsfzsmnuyzooxnneekprytsmk"
    @"tkmedeclaoletndygonlgrflpkfxdltsbzsrknzelocagdnnisaxayckvyzmaywnasgtbtjzhhvysbidhfvlfhlk"
    @"ehkosedkolktrfwkwlsnatghjnfpatgebgkidtltcxasurfmrpcklnbgaataiyhyhpgdlypddrwebtzclpoepaqz"
    @"hspfnyknwneolnghamkkhkdefhlrmkwtlelsrtqzswbtchtyehgtsnonztdegyimgykkqzjpwzencalkbbechsiy"
    @"dpdlksktlejngdktvosaseuoksheotwytsiahtflhdzsayurpmvdfssagmbgdwgamkatremhuepfpdurmocejpfm"
    @"becppasbsrndkptigmsgaxnsperskelftlwzcabwvybgzojyptjkplmtvwknetrfcefgjtbytszskedwjpnnsfpr"
    @"plolcmetjtiohesftlrtennlcerlhfurwzpmuyvdcxzcecjzkgayiykpstrssojnwyfwmktodejysedihyamvyut"
    @"fhspiebeinhngdlakbbbcfcmiyeccxlrwlbeattbckghlezsctjyammsfrtacmtywyvytpeogrsfsbjeksprfedr"
    @"tsbdvdcyfxskhnryecbbfybsrncmrtbtskhemdvdzejesohfhycxdwlrvaamhsmhytyacmrkchheztchrevwknbe"
    @"dkjybapstnnnndhnbadynshgndutbyuestbzvlstcktbbthfrkwsckpauoleahmutdcywshhpdsbuychaxfwierh"
    @"gwghpmfyurksmnbafxfmlrvydnionlcldlnsvstdtydrmttakgderdhfdnbbwffyuyksmtsasatiiscthtfxiajt"
    @"jtrdkpgheyjlhfahiypdpsgheowygdpdzcasceknonbddnssmkcwfngylkzcenzolbgycpdyctvtprbzgltptlmk"
    @"dwwedpbelecfynlnbevswmflurwdfygrihfldyrltowpskuygojlvawkahutiotpwyottbrpemryoxuytpztpand"
    @"zosaktgebtjsmdhhingwlansleamieyaspskiscnrsqdndghgekiprgshfpssglefhylpejpteneltbnbwbnqdhy"
    @"nnpaotdeintklbjsyaftbzjzbksblojycfrldmwyhpbtbygtlreowdesbdaavwsolovoyktndtmnmudicktdbaks"
    @"fegtnbcwgwiajkfpsplfvsgwcpsesfpassbkuohnvomuvddszoprsnhnfeledywnaxspfsoysotkrftnskknsegt"
    @"btmetnptvlrsdlkkgeincahtgumtmwynmscagmceytgonecxcxhgahgodehtytvychutstsbflprmndywpweadgd"
    @"dwjovdveyarlbykihssnurlalneychmkaohsoxespeasceameecfmtlngorsrourtnfldwothduemolentfeguol"
    @"dtwtosdnbtveythhcm";

/// As kINKBadLastKnownUR, and says that the output on (0,0) is spent.
static NSString *const kINKSpentAndBadLastUR =
    @"ur:xmr-output/hkadlkgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaautttteimjnvlzcbzlendmwykeh"
    @"zsgsrktiaskgflpepemhyltogofyfxfsleihvwndfelbplrhbemsuodyytcaptkikichrevsismtrsdtlucwrhyt"
    @"ptknmwdwtsfnbbzedwksfruyatpeoxpfrotdhpswwmurkgkestmkcpyagdzmgrfmtoesiyspmhpektpejosfcmds"
    @"bsfnjpbtkguortgwgwadayhfwejtjyttkgsnhpclzcfmzthpmerffhlaytntmtkevainterllakbgaprialdyajp"
    @"seataesegllolplriefeiygsospadmythsjngmfghevwtdwlcylgdemykttyzorkqzgrretnbziochmswewpetbd"
    @"bdwfwprfaslfjzbaneleqdptfzjlfnhptsfrjppkdawkmsluuebszcfxsgzcvolsfmsekgkgsrlfnshhlntngtnl"
    @"vejpoebnwpeelylbtkmdbzadvelkwzbdnttlglgmaakoihmsaewzjlsnhlimfsktsrenhdhkfdpluyjkcawlpalo"
    @"cmvdmkwdsosomofnjliokelgytztimrprfskdtytzsbedyztetsbihhdaaceiydtpkgmpriainkebwiejzsorkrp"
    @"tajlbyolcmwllbcstscwjnmdgdlglpbsrodttabkbeaocskkcwfsmufyfmjzttvsdagywtpkfwwsvalulahkiyss"
    @"httiidldjkcmtsjpvaaholoxspte";

/// (0,351) in place of (0,0), then (3,7) and (0,150).
static NSString *const kINKLaterBadFirstUR =
    @"ur:xmr-output/hkadmngtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaahlwnkogmckdistkblscwzebdkk"
    @"kpvtbbchvshskpbsvdbywnqdglkgsnmkwflarskbiypmbzfwfsaxfydsuebarohygdwtdkteiaontaztsbhshhgd"
    @"byghgapsmoloonaxzmntgwvlamdlperpjlqdmupsmdhljklgoxoloemkcyykvyvsoewntkadaontldbedwbwferd"
    @"uotifdjthhssimrhcsmotlqdpewnaanytkbzgomnvlieksgajkpkrkgatsjklfkbonjsneolgrpelnndptrhmhmw"
    @"eheycxwyletegrotbnwkpegomezmbgaabanbtiemlfjzfdfetbhhidkpdaisjonybkfllgjkgafsndrybsgylykb"
    @"idssghskjkatrtqzjnhlvtfetscnkbdnssrdpatpadjedegoiylptttdswwkgdatwzfhcsbsgwhpyntotasofdcx"
    @"eowlcffefplbtpaxbachstdltputttbgayadtibkcfzmbntaiyldtaneqzzsutkkylptbgrnkbvdbnkbadvwaaht"
    @"jeswsewplrwdwktkbegohltnaalfpyvwemvtatttsbtsfxqztpwmgejsbgjovezoylaahsknemsemscxetkiiaqd"
    @"hybbfpiyssfpvteclfresbesuocsbdjsleinstsbgolkzebdjpbkothemtuebbmwlkmovtlgtphknlkicttkaast"
    @"cfmomsnefgglrlidgafprdaocnjnpemo";

/// (0,0), (0,351) in place of (3,7), then (0,150).
static NSString *const kINKLaterBadMiddleUR =
    @"ur:xmr-output/hkadmngtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaapdticwtecakpsohykiameyvdwf"
    @"cnftckmwinsnwsrlmytsjkytdakkvycswfsbesotgmvomdgepsbbwnhdsfwphsjzqdvlecaerlwttoidwlotfpro"
    @"jphpflbebtrlwdcehheopdpswflbspwscfcafeksrlvocxadehvolsehbgktlyamknhfynveftynytknfwrshffz"
    @"dnntlrzorppsdlgefmlfkimutyolcxzeryhdcflnrdpaiamwsacywzktytlfmkqzynsflfqzdrzewplursloaops"
    @"spmwrejedwkieeisdttbesasdtlpterfadingmismtfghfrsdngmylktghlbvwbbimtomhtkhfghdwsketcytold"
    @"zocwpdtodkmddahsdldpcxpymsdahsttoybgisghbkdkfspfvylyiazsvdnscttoiszstbhlcylncysosblpveln"
    @"zsswiebynbkncxguglutdmgymywzkpgswmlyvaecvtlpindtpaonsswsreamghhfynwnknfptswmcmnlmdrkiysf"
    @"tnmttptbdemyrhhseeiewlmopdlnpedrlkbkcphtwdkkflgosfwecwwekicxdngoonmkkgdnjtptbzoehdtkurlf"
    @"ltndidihcsonjzuokogtkkpstdsfzerttiesckmsgwhfrpaovorkhhhkotsomhtpoefzvyaszcqzrocyfggagsgh"
    @"tiioyldmjpqzcspdidsrkbahgtihpypt";

/// (0,0), said to be spent, (3,7), and (0,351) in place of (0,150).
static NSString *const kINKLaterBadLastUR =
    @"ur:xmr-output/hkadlggtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaaswfponmerkjlwddnurpassahfw"
    @"aytphyosrkplfgweceprplglhscxhftbvtwpqdatfdbtgysfpdamaawlssknldtevavseedewtdmvsolhphpfwcx"
    @"bshklsstkpswdspkosckwfdksbtkwfbbaybewmldbyttrosawesswpsscltnpaestymkclahmdhemheoollrsrie"
    @"rygslomnplfdvywschihpemtynbgcanentbthpecoemhltcwotlbasatgogantgyqduofrynzemscpprcecsfsia"
    @"nbmnkgwknsgutespmyaeatdmbemtknurtofmlabtptrymthyryidletdntmtutpawsjprpcnmofnltsbememadmw"
    @"tnzctlzshecfpfbwdkidcfwktiuoskktproswylkldmhiddmgouydpgslotpbkurgmpsbwsamyemhyjnjksksrto"
    @"tblpkegmfwfdtsgokeatglmuosbwfezosodwmwlgmupefxluknmwbtdteclfwsolgsckrycedmbyjeperfnnbacf"
    @"rtytldpllsiajycpmssbyafernwsjogsadeotnlkhsndotfygwolhkbkisrpwmjzprfeisrktesrseecythnpmsb"
    @"skvakkbebbcygrasoyhhpyhhdmjkdkldykrewtkbmkrfaefhntmhvljejsfpwmpsidlomofekklnmyldjldwbary"
    @"srhncpatadmnksmuaevaaxfxmobwcf";

/// All three, and (0,351) after them.
static NSString *const kINKLaterBadAddedUR =
    @"ur:xmr-output/hkaduogtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaafmgmjtmwcswfaawendhsgskskg"
    @"oejkhlswseuolpnsjsdpolnbhfgtgrfwsfzsktsflphfbylykkfdfpnerovwjegyheatstfmrfsoytnblfztdtjl"
    @"iakibghhftnbhsjzvtjsntcngozszomolfcaonnlcnctaytnvscmlacxemvtwfihkoidursajpamykjngtchhlet"
    @"digehncxfesekkgmuyvlwemkpfsfkbaekoprjybgmnvwnlvtztknoxattshdkomksbvagoetqzuonymkrhneseba"
    @"ftdnotmndndndppejkwfglhfzowfguzofpglaaiyflbtdrhhidcxryrllbeokemyrhhdsbnndydifpjkglisrhjk"
    @"prwyndbscawyrfhlnylfamuoceetlktpoxldfggogymnbnoteogytbmnvosozebnsggwdyzmwscpjottdrpekpti"
    @"skctfhzosspflfhfcpdsswwfadoeotpyuyhhhhasurcecsheteknmntyiemntybdutludrjsnezckbuyethghhbn"
    @"pmrecflnnlmuwndpnlnndryllfwfyaehbytbpdvehdltlpzostykbkmwlemebzfpoxpebspdtyseamjynevlfwya"
    @"cwkegtvtmwoxmosnnllrdeeseodpamjlvawkpmnednstmkztfmdiahoxvlbzfhtlcxbddlfgwsdytntltechwead"
    @"speeqdnsrlftuysetlwytasnwprsesnylkmtykckkshkdptnpfinjyqzfhhhhdoyieaabkwssozmtssrdsaeiobn"
    @"wzfmhtmuclkpwtnyjptdmnimmebadscftsurnlkimkplrslbvduylafscyprlenblgptvykpfrvadwcavdvetbcf"
    @"lebngmurialr";

/// The same from a hot wallet that says it has the fourth key image too.
static NSString *const kINKLaterBadAddedKnownUR =
    @"ur:xmr-output/hkaduogtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaatosaihpltnldrdlutttesaoxid"
    @"wdwdndmnbnqzynoxiydkcnbapliykeltsnhsmukpgwfgcwrnsfguktnburbtjeprjetilyrhfnmywmlaswrfwzpy"
    @"fsgreyamctrsvelfytmedrdwinfsurpyvwmtkthttyryrsmespdpieospeynatjltlrltnfhgoplcsdigdtltlvw"
    @"sphlcpuocfiypteovdrtdezecamkpraeuewfgslytlaacnkickwpoxcanllulotekngytdlygrhdahmtndloimge"
    @"engemsbtrnfxfnbgswjecerhjkbyftwysatautlgamrloynyykjltosaethegsjlhnpagmksdkbdwkbawefpcpim"
    @"plmkhereenfmmkpdcnrdhtvymnoefzzmwtyajojlctvwmnpfgasrnymdcysriesbiamkftuodlmnhgmtrfplvahl"
    @"ihdpuodsnnwnhlsfbbttdmclbyrtpyamqzfletpymtoynscpmugowkdplftppmmdykinkoiyiymhjnmsksrksphe"
    @"vltbsnclrltlmthpemjoutspttiajtwktbhfswtylnsojlvtlskbtpvtzsbsaovllrltcelepehtbwetfnvlttkk"
    @"stjzkkdtdsjnlgfmrnasonnbolhkhfclhpwpbgcadmytwdlkjspmostdplhgutimpfwproiadrhnkbimykmdbdpa"
    @"kejtnyfpdessnewnhtasrecaksiehsguskcsjecntdfgttosfnqdwdhprninuossktrhmsbgfmckgrvwmnwlteld"
    @"skuruouoclfnremnsglfbzylsbbdjodrgopdutvdlbcertjszmrevdiolawktejocnfzswtncyeohdmtadmsiajt"
    @"dtbscnlgiowy";

/// The same in the format of older hot wallets.
static NSString *const kINKLaterBadAddedOldFormatUR =
    @"ur:xmr-output/hkaahtgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaahejyotloptcfknaogohkkihnpt"
    @"vydloydysrkklaplmhsgotpsylrtmhcskshtlofhsbsngwvapadtsfwpimayjnsautjnprvtsavaplwyjpdrnbaa"
    @"goayfmbzhlghimdkoxwyimzmmwdyrnsoqdzsndfnkntohhvdwpfwnbbtkiskvdmebyfxplkggrhsticnnstigtko"
    @"rslsrkbgiyfwfecsgwetfxsscamwtiptmyzcwkdlpmlohfnegsdrsgmulojpdnhebannlpdnfphnmovtwzfhgult"
    @"lflamhfgztsadlierpvschistnenmwuolrglhndrryhliafzcpialbhlhdwdfyvynbtsnbmhaedigyzosbnblrcp"
    @"btiylysgecrslkiyspwtmkzmpdqdvycnwkfzrsmwiswngefyaopssetpkgwnlpkggofswdamhkmtryisvtpdbbly"
    @"dpasetatjtbsynfdjodlzmkpoxfrpdtkbnsrndctsgeewkfptiimpmssfwrebdhkfhsnvalgssrletaoaawmgrnb"
    @"ioctpriafpmwzosobeswwyaelyhewpfrhtmojodrfsfzhlotatfxurlktyqzaxbzmntkjznnhytnahlddsotfmko"
    @"lkveatdtnevopepdytamiozsgmimfxhguedkzsrlhfqznsdicholpetldyfdrstysntndeprntetpssrnyntrywz"
    @"lufxsfckbstnlkwthsfyrsjsiylovdolvadlotnylopfcksbfrfhoswelpgogalndmbskboxnyfzianngwqdgubn"
    @"htpaiytsrpztdluelgskpltogebtdklsjpatoyjnjoplvycwhliygmnntsmuwymyaadmuycwsthgenzcimdkjegt"
    @"aoaygrfzonwejldioeisoytliarhfxcxnswdfhgsmyvopliemoeceyoslylamsrfwpkbbkcewftlmnlrcwlbcwgh"
    @"rhtbspcxdtknimvyhkleaxkphllpwtkkpffnjodmpffleovwmowpkbgeeoaspdreyabgmnfnrspmbnchuyursnti"
    @"ltjotpzciogtmtfrosdnfprdzeimkkbtfmlbnshpnspdfxdngswdmdjekifycxnnsrtohtemmneoryhpaehfsrdr"
    @"mhehqzztgoyatppejnfldagucfpmdpktbssehpldvwmyneatzcbwuyjngunnttcnmokksfosrhfhrltiaxbgckce"
    @"iniajkckmwjlieflsrspiehyuosanlbwgyrdasksgltbmhgdztfncefmmdaeeeiaylfseszsuofnbglbyksarhyt"
    @"vacedemdjpeccpwsrdhdbahlisjtbewegwfstafhmeghwmrfhgtildwlkngernfgjzsegstsrkptkbadmkiowlih"
    @"swrejpiebzmuyaclaxgrsfndnldylncaeyashlhneesrbwvekprepmmyoxjtftkiuobstadtidtnptpdkimspeve"
    @"mdgosgnedmksmyehltbykpnbbkwygdbwwesobgwzrnldktlortzesoidaymsvskohkndfezewztiwmwsvahpfdrd"
    @"dpdteyjlqdbaverfkocaoxaeasetgebefpkgksfxtymnclndgdzmzendoytspsiafrfzatkelevydrrntevdfhrp"
    @"bsfygavyoyfdjyqdfzpkwdlrosytdwgsiomkemrltdfgayimpldnlekobzstcnnyutfzbzghpyaatowzdwiaoswt"
    @"lpwsiyfmaajzndlupmdirpasbdtnsrhdsgolmytlvwhpgmwpihosbwnyeyhhrnkbutattbcmgeryenkshyvsylyn"
    @"eepdiaetwdcwglemeymkqdaxfnmetbhkgspemslfmuimahesldbdynpmbepagshttennttchfydygezohfkkztso"
    @"hnprtkstssjystecdkvylbaobzzmdmzclagecndinlvtrsmdpddwhldkbbtlcsnnpkesbyiecncefzkiatclrkba"
    @"knadskdlbkbdpscwlkntpefwamatehsrmnsoqdzondfgltlauoplptdijoutttmnfehgihbsjysgfzglfntkkohf"
    @"iosotockpypeosbgyaganskbqzrtdyisahdwvlsboxrsolaogocedpur";

/// (0,351) alone: fewer outputs than the wallet has.
static NSString *const kINKLaterBadAloneUR =
    @"ur:xmr-output/hdwngtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaazoahuomysrctwsclttwzotgdpems"
    @"lrfpqzlrcpjpzeksuoeehnambelrkkneieaojpoxbntylyhyfwjtkesrttwzcfnlmtfpryhkflrhtnvdsklbcsss"
    @"bnisvtuthymogmecoecponntdiktkotbuepsonwlnsktttludpcwolguvsswenkgbgimhnnekowfdwaoveztktso"
    @"ftbtvtsemsdloxhlwmwlzmmheefhpkbninfgwzwtgsstsokszcjphhcacebnamcxkkeoehcwmdnnneimkiaemnsb"
    @"etesmsglwzvypdkeuobalbtddmtofxsnsaahpafxfstsmyltjzflfrehsovybepmuewkzcdwdrltvdkifdahoeur"
    @"hglfjnhnmoaanyemlpbdsalgdwgekgnbheghgrgsjypmnevlihyaynamflayecaxceox";

/// All three, and (0,350) after them, which it must accept.
static NSString *const kINKLaterGoodAddedUR =
    @"ur:xmr-output/hkaduygtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaaiefmlajeswzoidbbmygrndhtga"
    @"tasrrpnbrotaetdasabepymtutfxpayawyutssmkmooleydwtohdvakoytasntfefputrdluswrkhhttnlmdbsse"
    @"gotdvocscfzsrnielbtpvwspwssndnfxnnzswflggrotmwjpdlsfnsgwplcfaorngrhgesutrpesmnvdesnljzrf"
    @"isldyaoshnehaahtiaoxwneyfndkrygschtevswekkhtpfnegteeseskoxpsdtnbwdvyhnrpeegtzsdrrlrhsbjp"
    @"pewplplgdtmsykeohycajezcdlosmtecbnplkblgpstamtztihbsttgtwszefgbnuyeekgskbzjkahcxbeaaflrn"
    @"nlcwcmeonymwdwotmonytdteksnyrpjllytbryoxlgierosftpvyndasfsdtaszedmkgmwdswtutgmvalgwksoze"
    @"pdhteybecnpajtfwjkwnvdgykkkijkhtiaqzlogujykozesbzcvlnbeohyplfzotwlchgygokbndspwpflvaeesg"
    @"ryosenasvlimgodagrgrcluocmkgpsytpmtetdvdvlglzcdyfgfypmfpgdlaoefhdktoasgsyatocpylimlsssjk"
    @"tlgtvlhyfgoypttsbbkgtamkptrpwdckwzbtwtzclbesssdeleisgsgdmkgldkfphktyvawnecqdbersqdrocnuy"
    @"stdwlachahfdwkltbardhymdemdemykbldrspyuorsntfxeylggdbzenzsmyjtlevalansflzcpafpbgyneyssad"
    @"htktjzbnamlolfecdijkideyamgmkildsfjyoebzhyfwdstttypefsaaldzslgtypsvyprfwvalnlpuywyfwmszm"
    @"btceguisdt";

/// One output on (0,200).
static NSString *const kINKOutput0_200UR =
    @"ur:xmr-output/hdwtgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaajkmswyuoursomhfdmotskiykttca"
    @"hhvdjlhgfldkwnfeotjyhegupmstoneymwsbldwechkbbemdaaftbztblfiontgtvdfdrprhjntedaiaplhlwyse"
    @"jkfxnlcsvagaltvdcegtvaiaoeswloneotaytynsbskeprasjkfeiesnothpnnckvecazswkgmrlwdbezcwfkisw"
    @"pytshhhkgobadpuyhhseiafzlkimlgaxzegyfsjymtfsgdneolbbwkeydplkrlemosiohkhpwpdngokgprdilbba"
    @"zolumeuefhkgwmctiyhhhtmwpmaxjzwsoxfrvlzowdesondssrzsiypkrpvtosnlbavddtfmjepmgthybnrfcpwe"
    @"hpkklutbkpcfsbhdrnonhpiddwbyrlrdwpqdvtmnmuiodmghahotjtlsaslrdegyhk";

/// One output on (0,201).
static NSString *const kINKOutput0_201UR =
    @"ur:xmr-output/hdwtgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaadlqzehsewpbghfwfnbwpnlmsgebn"
    @"vtbyidkigsdewffttbpfbncngdbnkpaaolwegtgyatdkpfpalscssweedsvdemlkbbbkdigywecfremtzetbjyuo"
    @"cfwlvodksggswtjkswvecfbkkklsnyuyfrsgkskkgtpkneplhlingyynskgansmomhesgoprhtztbgvslyjsckwz"
    @"cpldhltlrtwklnkeetmwdmvtwlkomdpyuesebwinzohngtzsrfhpwelpkpfeinmtwlaxsatsnejobgidadrtkoln"
    @"zesacfwyhyjnntmovodijewpytaopddlhdvdfdpdjnzesgfhcycmnnbwiyaaolfxnsoteheeonuoweutaxfpbysb"
    @"tbiddslohnsgtsbbfefmdnihaxwdjtgmlsltqzbymnhplyiestzszsiaatsgbavent";

/// One output on (3,7).
static NSString *const kINKOutput3_7UR =
    @"ur:xmr-output/hdwsgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaamdoenywernbnaaasrfctpdgemwmn"
    @"vtdyssnewpgydacxaspfmdcaqzeozorosbuoioayhgnswprlclwzskfpwpcmmuwsetdabgronlmsvtvwroclamtd"
    @"gevthtwfuohnpywmfwcfvyftuosrwegosfzccmetwzvwgybsswrdsrashdfdnbltoxsspypdsogucptlssrfkeny"
    @"ldloclfmjpzspyvlwfeyroecuypsyllbplhkehpmnddpwymwstoyhneswmhhlnrogrmeemlbpererffwtknewklp"
    @"kewpjkldrkzsadhgptndkolnihgrwzkkgykgtdvyuegmglynecieldvaatsnsbktottknlhpambtlnbkythetaon"
    @"ahjpammyhedpjsldlgytktkpcxpkksdlrelbhghehktdwecfwlhewyatvoiyaasr";

/// One output on (50,0).
static NSString *const kINKOutput50_0UR =
    @"ur:xmr-output/hdwsgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaadthnaydluyvefshdbecnmowdgsoe"
    @"ckressadatjytyuowymyrhzcmuiezcgmtodyjtcfbzpalklyascarppsrfnbsoesiozcttgeaosftatkhymdmoih"
    @"dpltrtecmowtyadigliakksrrfolssryprwekoftrffgeobkjezednflcknlnsyalkdsnygmldrdbbcetpcpaspf"
    @"vldpytrktibgmduynecshfwnytldldnnlsoynywlgeqzcekiinvwkbtywnbdsbskidzcfgcehyltjsemhyhsynfw"
    @"oyeypyfhlkeyaxwnlaahfxrpesceckdilykklemujyaafminfpzcgdryrlsbclswbnryiaetwdkiluaxdtamwloy"
    @"aeataoclsoeospcmntwezehyhtkbynbasazsvlgaiswktotopscannaawlykplut";

/// One output on (51,0).
static NSString *const kINKOutput51_0UR =
    @"ur:xmr-output/hdwsgtjljtihjpjlcxjlkpjyjokpjycxihksjojljpjyaaspfeswpecsrhgacpvsdslpiabkvw"
    @"ehcxkeiogrpedaglrnltwktbrnldrsktptvtledyrtfhmodlntbngepeswembwtaghgtrycloylnhdtsbbfnsbca"
    @"mwmojtheidtlplluqzbkzcluytntwfvtykhhmshtwfcslrtsoepasnledsfxgmdibzimfpfebkmsmdidfspraefm"
    @"atcwcxfmghbbvwtobslnidftadbbvdptuotsfnpfguecwlcngokpsbdkfsvotaeotpcmsemwmhhflrhplrlbgyao"
    @"ztbawekkkieslrcedyvecxztglbzctknynsbhllelfrfhdttmujnjkjktdwpswdmfeoyfdludwidcyatlbgegegr"
    @"esdyiejtkpdemwlbqdjzreweaohdtkbdcatepstosrrybtkekbihoebdykmnghms";

/// Spends the output on (0,0), and carries kINKBadLastUR's outputs.
static NSString *const kINKTxWithBadOutputsUR =
    @"ur:xmr-txunsigned/hkaygogtjljtihjpjlcxkpjtjkiniojtihiecxjykscxjkihjyahwflrtlcactlboyvslk"
    @"dkbtbtwddrgwnndagyuyrpjnsfwniewyleosidfhynutbsvwrkwyfwctuyfzfzvehldehngoiocftpfmndzcjoda"
    @"grntiaoxoyjymtftbblkaoahahsntehemtwywncsbevycnlbpebgguvlechpfxknrpqdolwpiamydlonaynysswz"
    @"wllnbklyehenmyjpahktaypkjshefhndenhpcklrnlgejozspsfgfndrrhfhnbmnjtrtfgvwtlptgdflfmksiowl"
    @"ckdkoymugytirldelulginihjkrykobdkiiylabsgemukkvwzsvycfjpgmjefsbslnutuewfytplpacpdnkspkck"
    @"mondrlpynbgawlpazttolftdtkahvwfwaanbolrhptpetilkzeatzcdycafpsgnsaoecamrdttbngwuevsisjkce"
    @"zetnzehtfxcfhebdhelefdttpremamamyacfsbfmdwfpureeryiyzcprcflpasvadyrkhpcyroesdafdbneyiown"
    @"mubnwdinnblrdtgsjkjotscandmsnswljoencamofetbesaagsjzstkbjsrhvofdvoeolobghgotcptifypljzdk"
    @"rsrteymylkwekopapkwsdnutjsnnfyhebekpnncfbeutdksgjelpcxksfrdrfddebddaotwddkgyknmtchyniewt"
    @"ztoxykdkndonbspehlbzioptnssghnyntlvybbeerppmfdingtmtpagobyrkythsspdafmfyfnzelehtksrybwck"
    @"hlaycwdwcllsrhfyrefsqziawdldhlesjopksrsacpgaynwsndwshtjyfmcpemesasctamgoptvyhgltmuwtpkcf"
    @"wkbnlksfjnvadnrloldmfzdatbasrplytkcllesnqdtywlglcniamtcawlbgmkchsebdkphltdfncydpqdclhfeh"
    @"devagetnmhemlkrfvyosrhzspdfevsinladewmlsbdhtnbbzwyspatbajllrahvwdnwsjljtcmmecxctzmtoeeve"
    @"mtkpgroyhdcepetpqdlkhhiejowtsbvawzrpmultjkrfmtkkehcedwiywlpfcezcbzzshedtrpytislsqzsrwkwy"
    @"pawmkpgwrstnrfrhspvopyltwtettsrsaeimeycaldhlckqzpysfhsuyzskkfdgdjlttjpqzurvesofnrswmaagt"
    @"kilpnlnyhkjefnkswybyparyadesnefwwfuyztttcwsahgsskiingmnntdmtltprzthgkelfwphluyjzttykrtko"
    @"lnvdgheclttdmenyswlgsbcflfjewsntwzeeoyhfkpwzdlsalnctmekbrkceryehmthyrovaonrsimbswmteclny"
    @"murotnghdsrfmyyklrecenswprgwlufzsklafxlppmlybkbnrlgdjzuyaajnfhynbthefmrhwmsacwmhontijonb"
    @"dwtojplybgltlkdnaeylamclnlhklecncmfmaylyjsihsomywzwnjtencftywfguretyceldpfluhsotrnlsmsae"
    @"jzhthlbsjyotbgkbrnjolujtemlpdpbkghaamwcpcwpagwteaxftwzhpdtlrtprtjeatswiejybsqdnegwskpfvo"
    @"rhfnisfsfzylpejnrtotkbchdaehdraxdtfxuywlcygmwnsbmtnbfrqdetdkwlathytdqzzcloaxhgadhleevoet"
    @"ptmdpymdadmwdaskksinntlthtflspltrhtpieplischflieempeihgyskbnzehldnghcxfluydnpmuomsyahtgt"
    @"olrlfhssrefmlgmufhyttigsvdwyetftiorksrrsgsfnylpkkibbdsosfwnyetwpsbbdaowsvtdscyrtlapsjtvt"
    @"lnteqzryqzcendcxtpurplgmeoosnbbwledloezekpiedtbbspgdgahltltsptswspcluogrclwltowndwwptnfd"
    @"fmcxmhuebgeowfihcshdhghtbgztgesnisrsnsftcwfwwzfyjzpmjovljpcxtposlfdmpfzmisetbydmpkrobbdr"
    @"eofzfefdvwfrflwesgmkwklblnrhryrylopadafhvstnahdndktkfrttdyrnayvwjntpahzeflihknengtsrlrjl"
    @"yncejetomkmtbsktrkdlfegubblaeywklsrfahdrvsayrhdatnvdgdtnatvdveiymubzfrcyhncxhylplgcezsnt"
    @"vofepstsfswtbklkrhwmskclzstipdwlwpgyrentswhhdnhehdledwsejsylghgshnvtlnamykleyanebzkoecro"
    @"cpbdfntspyvlmyvydaloutbdrpwzfecsuepmdebdnsjteottgtmtrytbwpmdndcljyehfsvtpelasgueururfzcx"
    @"dkrnpfvocfhtdrhpbzhebsjzkgoxvtgyadlootetenhtvyoxcykgnlwybtsofrsotneywkwmkklysnytmszemtwt"
    @"lylownyawkbyrsaywltbvyhytdvwlkmnswkohlsswmvsynadtnrotlltknktfshntiayaegdgyihvybkwtimuyny"
    @"ihbgmecmnlgsstgocmfpimbypafrvlkkurbyrtihihlybkdewfqdeowlioinbddeaeaehdhsisrlheenhdplhemo"
    @"chgdfetpgmcpctgstegspkwndsjzktvawkiodmjnfmfttltihnptpsdmdioxztlgnbjehgztsgqzvwetcldmglhk"
    @"venstnlnaywzsstbknrkbettfsidlfutlggheyhfbnuosnwebehgvedpjnlgkowtcmbswkqdjkftrslabtclpfmh"
    @"kspfontigoptftflecjpoykpkswdvwbsvaweisrljsbndinsndtpytdwlpmwnbdpflqdfeievlsfhtihvtkkcwla"
    @"rdfdztmthffnfebetlsgltadprhsecbsdplfbakkvschrswlvwgrfrclolbzcmmtoxlffdeyjtespaoxhlgyreis"
    @"gsvlveqzurbelpjplyhplehdcalnwmwppsvavobzjpgrclrhwnmsktfwlyjzwkzsaamsfmhkkobwtodroepktovo"
    @"iapyjtyaftsszodiwedpkedtaoyljykblalojsbzpayasbonsbbsbbfzlgglcllochpsasatjpdwloyllpzcgmax"
    @"rewldnecesksdktacwrstydrludwcfqdtsfxiniaaxwkttrkwejsfwbwrtbbynytvdgoeopfteryknhffmrkwpvw"
    @"ueroihhejtimdehlwluolywkaavtlaolbnmthksnykdmwdckzclglbehsgdrwyjnwkwylogrsobelntkotferleh"
    @"peenvlothnptotgotystpradmuinehidhljpzmrseorfcekbzeaewlhnpmjzcajlpmwpbzuoadfdemhgclrelend"
    @"cmkbhgmepmveaskbiahyisbkaofdntjemosonygtuefpahdpyadkguteprsrlkeeuryntytblsnlfmmnsrftpyje"
    @"idrkiomoemjeiajtyatppmfyfdztchnssbrfctcywydivsgmjkglsakgkgqdolftnnmeimjzcfttzmialgwsfevy"
    @"jerpfwpshkfsrlfgdejtoeaxwpvondihpycwfhotpteyeolpjzbblptkguvtchoelsntveihsabaaaeocwykbszt"
    @"vsbapkuoceynlrknpmtovlrfamjopyytatbtwdvtghwmrhsegsolndvluyesdrbeftlulpbdgaingldpzmtnsfls"
    @"ntbzvoaateythdkkbwdtlnlgsfteasrhcamnfmaecsrhreolzozsaycpqzspaohlnsjptoutlosgbyfyuttndwhd"
    @"lofgkbuebbuywmcpimcwmyjkrhvtynnysthktylaoxosdmwtatynrtnylfbkoyplfsbwmhbnykfnayrkhegufhoy"
    @"rfrsltfemomkasnewpuogrcxtdfgihzelezofsoywfkegoadsgcplrtoetfgjlfptlykrktkjnmslufgaeweglvl"
    @"adgdjlsnueotcxktfemkvyrnsojoflzeaahewnpalpgotyihmtnbotonmuzmticnbnnnadrofm";

/// The same, with kINKBadLastKnownUR's outputs.
static NSString *const kINKTxWithKnownBadOutputsUR =
    @"ur:xmr-txunsigned/hkaygogtjljtihjpjlcxkpjtjkiniojtihiecxjykscxjkihjyahserevazslrndfrcfko"
    @"resgetldjsuohfhggsgrsrfegubgrpisskksghurcxuejlghnsgsntticmoxiowkdmlpbzjosstnlanllrjnckty"
    @"drahvdmhaapmntwejetnpefngtbnwsynmhaxdyykwfrhpshtdwjevosnwfnnckihvamepabklotemnvlqdondysn"
    @"bnsosghgatvtlbbbeheodnhyayiemhuywnatotdahlfwztbnlshtheadwtosglgeoxenbsfnrkidsbcyrybzfrbe"
    @"iadasgisjslpsaisnnflespeksmeutiayasbknfzlrztjpstpmctldctsfwmmyfpsrkiuecmkgnblacpdppmkgwt"
    @"rhhfdeetmhluwnaydwemrnlfryfzclatbagezshdolfldnrlahvygdmsontnsouoahtawmhpadcxflatiohnaaps"
    @"desnjllblrtbldvarhwspyzejkehzeprkblfglrhcadlwfeoyaiskblriywesnnlmuwkuowprsplurnbnbkemtlp"
    @"fmiygyjejzutgdneceaejnndiespurrncsbwvdcalapypsvojyclvohlfhjzhnswdedehkfwkedanyaechbneevy"
    @"fegsnsdwsbstjsmdwfplskcxeyrocwiylnjznybnlbgubalkotylbacezmaoeypdbwatlbmnsbadgdvwhgsnldih"
    @"ihhgihnnkpurisvavlwniooefpsnfeatsbbwqzcyqdltaowyfgfsaalawnjncpsktekilndlettkeceosafshgfp"
    @"pdryfssodkaxlpkgnnmwhginlabedktihdhllgfeuewtktbbroieotmhlddsaxrsgmlefesgcssgvwmkweieesec"
    @"ldpytshsplhtrsgdfzpscpgsuoryfeqzjkpsjnvyadbthlfrltuyuykesbkgswrsgeehosvahhahlslgqdpkkpen"
    @"ahhhtooxqdsogussisrptdssamolkilbnedmmygdbnzmberlehatiobwcmiogoplcxdskngshnkehtoybacamydr"
    @"vdosjsprcwdppttkurttuyjkinlnztoxolcwrnbslsylahgeoslszelbiohlaxfztabzhgsnoxglredwidhsgmjt"
    @"gospbzzmiobzvomuhhldotototsotlvlenbkylctiyrepslanejkeeoxpaftesprpewmktosaxbybeuyrytnayly"
    @"lymdstgtrpkpzmtytswmkgvthgjnglbylsvlatmofttedpdmteonhpcwaajykpkoqzjnbnlbctbetivoaebakney"
    @"wkdrcabyfyhhsemoknykmwpfjnntptiainylptlszmlswtnbvstkosecrswtdncffeuyvddmfmfxpffzeokskoto"
    @"ylrfktjkchrhlfcpwdyaeeoyhepamsguwyuohftkiypegucmhhcwvlyljnwpmopyvlhhlelrfhcerhpylfplcsam"
    @"zojppsfsidfrfwprutmhlsknonpkmoaalarectketdeefzvaihgalyjplfdtaalpdtfdbgmucahhutheiogrhfdm"
    @"fdcswersetwfdwkogmbyamzocsiemyykjkdswnlslnhgbyhyrdfthekgpsmeeceofzjplprtoeroaxktjlrpmdmd"
    @"zcutckwtayglbzrplnryutfmaofdjzjsoewmspkersadpsiycmwtrladpfvwidmnoxhspedamnmobgbymubwmdfx"
    @"oxrtpmehwnlkbwurltvdhewyleghzodsuebwlbgwkosfdiaokoassrprgydkbzaevosejzgeaspfwdkpregmssyt"
    @"hfgebbinimesimkgglpfptkpsrlptacknycponmucabtbtbwfmfronfrfmfrgdhspkmtayzcetbtaycpwtgwaxte"
    @"ltpsgtlppdglrnielpsnkirdkiglnsdkfhjszceefpctotvwpdjtwffsbwcxplwscnzcbkvdmkhsfeknhhpkbbne"
    @"iorffskirhbalaadamdrwdzmvtcfgylsftsfhkptaxoeonoytniybarkynfltntsflolwzmnpyayvstovaadwylk"
    @"rlgdbnihjnoedtfptehsnsztiefwssmscmjpbsaatkidwnlerdkbrocwlehsfewzfnntflpmimflfsmtrpehehet"
    @"fhstbtjeztdekkylvotpkbderkdyjpswishffptsjzwzwesnylidintoimdncaksntvetboxbezefhhpvapsqzwl"
    @"vewspyhdaarscymehpjedaledlamnniaimhhonzoglianywmdinlwycmfnwegtbgaarlwnnewthkdwhppeaowkpa"
    @"ndpefgtamogheccfgofhiygurkahfeehhsdksowzvttpwtgsheidloprssrozofnpesfpmgalpcttygyssdsrpsw"
    @"gmlsdylypklyiajzclgocnhhaayktkcybafngdbeonenrssplnvlknlabwgroswkzsmoloeefhuyheynimguwmnn"
    @"psptwtnehybgveenyanenltnvofsmsoxrnhnsgjnjkfgnneocesomdgdaertiomslapdihgrvajzdyhpihoygtad"
    @"bnjsbggrlyksimzowzsrgyimctzodtecpkromkvdytfxhgsktdnngwvtotbttpesmogeaetpcmwzjkylsbaosaec"
    @"bamoaetyvwghghaxgwzehnfhaxvydaoyjttbgydpwmcnjzftiowerpkeoldmmnhstnhftemkrhjznnfhrniopmvl"
    @"nshffywsjsolsbdrjeoyweadkigdrlhhfemhnsbnyafrdpytjtmkylfnswotynmhlygotllpdndmwfhsryrdytvw"
    @"jkksvsdpasadzsgwvlltbnutfplguoghtpoldrgyvsrhdifzhfoepandottspdgsgmpaylbbctrkadbkvtiswdly"
    @"mksontdsghwljzzcsfbktnpeihbelfneuyoyketdgtwzpduohpmyjlskcxvalgrtdynninfzlnknihtdnbonmyla"
    @"vwmhylvywzcedtnlnnpevlbbwpolvdcksgbtrpememcphdplhfzerfykaoluemsgmnihlfftgwonhyknfhkefyhp"
    @"koaapffdeswzhlenpdjpqzvemkvymerknlcnztnsludafdtyahrelerlwlmnrkemmudklabgmudatnbysgwmdscw"
    @"inwdmdcmclgspyfmnlhtwywnfljentwyhpmetiprluonrpkicmdygshkdpjnlypfvoknttutwnnnoereqddrfxdl"
    @"cshsrdgdqzaxpsecgogafrdwkihslevlonmtrkdafxcwwptbsskosbwkztdmsrtpamtdnlmohnnydykktpatvwcs"
    @"pfgulofsckbyroroioqzwtwlehcytawdwfgwcatbcswndynnnswtpfledlfsenclahcssffzwsmuvtndpdbkwlse"
    @"iomkiduysawlwmjnflrpambzamkohhsnjpfnwppaosztltayfxrepdvtpmnedkwtstoejlkeiagoztghbkwycxfm"
    @"chahjlwssfwffwlegatojptddivtvsjsrfclndpmmhoxwzhdjktkuenylphyfpaycxhkjnksethlrtmnahrewlpd"
    @"wpjktsnbkotstsctprqdsthfchvechjllnsskiqdvaleecgmhfzeladidtfyahfgwfsfclpauybwlahhhsvyatbd"
    @"lufskiidcfyawflfpyrkjsqdronbryjsvenendpsludmlovyrogyvahspkckntftdmueghvoflcyhlpacwhlcygm"
    @"ptjkayjzpasepywkvwztdshnwfpljesfjnjzynrhistdenpkuovanybdndbajsstbstlgtdsgsvygmroaypsrsla"
    @"tlgdttfyrdcxckpfcktnfmhkcfluiyctjzfnnnzowejtdkhfkteydswmlrasyaotvywdwlmnjngumwjnurfpjshk"
    @"tovwspbbdldyvokkdrolinylurlofdvynycxfzaobgstctrpdensrpvwksswktpmkefzghiokpvagdmovwpfosry"
    @"amplgtwlrllffnjlpeisprhpdpbzvdrphptygwdlglasuevdwykkaovolpdnrdbbasctktssrp";

/// Spends the output on (0,150), and carries it.
static NSString *const kINKTxFrom0_150UR =
    @"ur:xmr-txunsigned/hkatrdgtjljtihjpjlcxkpjtjkiniojtihiecxjykscxjkihjyahgeflhddifxkpntbncx"
    @"vshgeskptbjlhyldlncxrphykidwenkspfahtabzehdriebkoxfgvtrdkkwtssotnlcsksdaiapdnlzooezeiykn"
    @"utolhfhpfgssdtlurpiatnmelgntvehprfdwzmoysttscegsamdspkstftndlapsskuekiendsytecmeaecnghon"
    @"btuocwswvylbylsannveseckfpdtutsefspeiovshetefmgydwfnbtlywtjeesckveotntrorofnahlgfevybgon"
    @"cptnwntomkiyamwedinbsguefpadwmfxlbnbjkhfvliyzolowlberpvduelebsttdksrwmvtttgrnbkkwyhentfw"
    @"ltylgedtnyktoxwktaesosenwlksfpctclcpbduyvlvyzsnbuevowynbynlyjlonetjspeianlgmwdjzzowdahia"
    @"lewsndmeonlklgkpltutrtgaoeltsrytaattwljlwsgawzeernknneotjoiyjofdskcmfwfrtacfghckptwpecwf"
    @"otwnhelrheehytlgbztlsrcfzcgliabzprfzcykkroecsogyioettljprdtiwnctoyihioluhkctmebwmwchpeve"
    @"nnuyhslkkodniylkcmkomdfrolbzhhietlbainguiypldwzofzgoayempkbyhgctbkgmhdwmdahhltlokesttefz"
    @"ykztattefhckspgtfzjzzmpfolossfknlpwdeyzowtldhnmydlbbtdbsrerdwtlrhhghaornjtfpnyiswpuocffg"
    @"fsssspbnlucnvwgwottnihdnfpnscenyldjphfswammdcpbtdktakswsjlwlnllysnmdfghhprhyjotpjtoldpdr"
    @"urdpntnybttdamsovefymthlrykbzczcolmyashenyjzjzgwrsmdfdksteksdtenhhrkidinztaysaksjkaodtoy"
    @"fmfwgurfprfnmnuyktoyseaaehwzpktbiadlmowkihcssnlulszcbyehfxqzcmrnzcbnmoehmhidlpecvaaygyrh"
    @"kgsbfmsajstynefgihsaadihgllpspbkjlmeftfxurmndsrlplbzdmlrsswmhfjelfcxcklnsfzmfnctfxcwptgl"
    @"rtiakkdpnnhydycmmslsclsbqzgdcnltkeeoiytifhswnsaorosftyeezmpsuoykcymwylfdwymwecotlegurery"
    @"fwrdynmwjlbbesfljnyakoyaadmnskpkasfnrsweotctldbnbbdapsynhfmohynbstuorfbzgstywndihylsdpze"
    @"vlstqdbgfxioiyskhtssltbgnsgsaddyjtnszorlnywzvsmowfvyleayaazmtifytygsjlflskwlisdkvscakefy"
    @"jpmnheinbwlyetqzfdnygtmolktylbonaatpmyoybawtgufwoejpbbrdgodmoyeypdflrprtlgcssbeorsgoemin"
    @"ntztbnueuofyoxskvokgcxbbaxaxylsaskkozmjzaecxgmjtlfwlztrefspmlyrhpyvypardbaamhssfwfeyfrdt"
    @"kgcahnoxaedpbdoshypsswcpurdnolpmdypkctenongotyrnjsksrndrfprpuykocxzoenwlweiyeygtfzgogrkt"
    @"pywpnbetihbzottptybbssstwpfpeofnpsjlwsswldcttbtnspcmkoykvymtwyjlnbatztspotbkbehsonmhioay"
    @"gsidspbkeepmlsolvdbycewznysbdpdslsbdkscarhmsbkpkurkpylvtdljtnnnyjosbhthsbwgwcxmknlgrrowz"
    @"ytfnvotyveosbgktjtadgomymktkchasjpuobwidcstbeowsimdlwklughylkgbkiavshndmqdonktldstsaktte"
    @"uemhctsrhhgtiawmglsppecacatadmststzownbncaqdfxjlwkolwnotneasgdrkdwmufdmuksvewdaszowphdbe"
    @"kereoxbtkektqzfhbymhkgcnclutaatbiagwteadvslufdsfolrpheeecnbgeezogyldcelpmsykfgmwmnkgzctt"
    @"yksstkcpoeahcfaxctfrckztlkdljskkwkpmptgugarybzveftdmplfddahhdkglwefysndwdkeskpmovylfkkao"
    @"oynthgmnaxcawyvtzsrkkpsgisesfsosvanyrkhlbdvlhkcwssatbzfmassrdtpyfmuycxnspemdvaetgwhkhflo"
    @"fzgrgyvskigrwekgfdgtbktliospwpltmndifnswmwgodeadwyrfadcwstlujzcewtticftessrncwdtrewdceta"
    @"tslkpygodwiymwndckhtfesnhsynctoncpptcnhsjlzmlbvyhsbkvydndrynrnrfvscxdyjlaxlsfheofeidsreh"
    @"ndaskecwgmhpfwlsfrkkfgluctlfceclgusplbbaiydllamhbblpmygdnyrsdtvoinnnylathydehkimetnlesda"
    @"fzvtbeuytyeymecxftwylazcvtolwztpvouogmtepfcxdmfebzonetgmnymogmfmcktynehnlblpiovomowncept"
    @"fnpdlulozokbahrydtrywmfepeadrnpstatekgenwegujopthgwkgwcltbtblsjpnllbsogylgzogmassadkcfve"
    @"fesblfnscwgodtiouynskevdtanlmepeskgthtsktsspcepmjllbcpytdmynnsdrhphpjpfmsfmyamnnfrlfyakg"
    @"utmdgwnyreltpywptkglfwvotbwydypyrnidtosndskpfzksimiakntoytkijnglonzcbslnstgsolpmaehemdwl"
    @"ielodlosfwlrdycybslolftoflfxehfhglgmjkzcecbzhppsrowmlkamhdgwayndlkbacfpfeyasmuyngarogllr"
    @"wkosgogmdadkiddsmucknnwlwnkpbgehylpynehhkpfljzswlfaowdgmcwloiyiejtstfnhkgrhpsbluiasfgtso"
    @"vwrnptindtbsjkyalgcanbjltdbsterncakgrklghfgygmdpbtjtfrgsjksesafhrfpspensfwprglfpdkhfrnct"
    @"onynfmjnsbwpnlhdhkdrrffnqdcnndiansrkftguwprdlaadlkamrtttvwreplpymkdnropfltbgrkvycppkluso"
    @"tlbgimpfnbmngmwewtlosekpkpgmtifpjppfcejnbnhdynrhrpotmhpekkcldwcefxgwsfmewtkogolulylgdmwt"
    @"jpvwhfdrambgfwtisfgurdpdbttafwgemntaiefpahaaverohynnvtkslrehtkrypsjnmdluetaeuegrrlhdpeon"
    @"toehimbboteygwehuegtgystjzreosaabwftdnclgttltntibnynmdwdsngtqdaarnhysrnndysbdinlcttttebd"
    @"fdimfzlfiebbkgwztigodkdypajnhltkdelsrkmnvlmwvdvakevlmhencydnwezszoktvlwtoxhykshsfdgshpeh"
    @"gypfkogsaachyngsksbnfdkeiofnaogogavylrtdjzpfsebkhltyweyloebwseehpavsylgedtzmhgdmbbehfxbt"
    @"mhgdvsbklelnjelgurioiozslkdewkolfmgslurlyataiekshhwzsneytdghtebanswkcecpeerdrnzecpmeiodk"
    @"ecmuyliyvyvwdypezscpjlimesbsmstssffxuydppraxlahsdtfxvlsaurpswzaxzczcimbkpttybtknftidsadr"
    @"jktdldtnltgotbpsgybnbwuojyfz";

/// Spends the output on (3,7), with the change to (3,0). It carries no output: only a wallet that has
/// imported kINKGoodOutputsUR can sign it.
static NSString *const kINKTxFrom3_7UR =
    @"ur:xmr-txunsigned/hkatimgtjljtihjpjlcxkpjtjkiniojtihiecxjykscxjkihjyahqdvsoxwfdwsakieern"
    @"vepflyaytnpeseioldtsclbetlwekiotonlrpamnvdnyguvdldwyluiolatnfdkokoluwtylrdeejpndgwdnoljs"
    @"pylaryemlnykcldelkwstszshswdfrnnemidmosrioludisfhdmonbiywflgswremkrejovyvamsbsdpfyiyenvs"
    @"jokkptsofdiaynehdmhebzlalrgmlenerkahhlrydelgmemseoiyzsrkatrtnncarybaktatlrgdeocktylppdlr"
    @"aygalfcernprhppegtdakkmnayadoxtscfroldfglggaprqdjswzfpenztsppfnycsdmssgotktejpleaefngand"
    @"dejpdrvapfswcawthfkpfdfminlodpkptnaxhsfzeosownfxzebtjetkdyihuowfkijerlptythftezcmesenlwt"
    @"lrrtotuolspmrdfglgaeldrygumoadskfynshkwygwhtuofxkgztbewtdibabtgwteaswdguplguatdewmktjove"
    @"islsgukkpltdahenweiaidgdqzmkzszetbadweceiatlfhykrkjthhktisvolrtasthgjsisbtmwzcfecysogwts"
    @"utjssswzdeeceotnsomsrnsgyknetsoxpfvamdsaimchtiutdlonhldasodkpttkrtuockdplpktbwtlprkgisbe"
    @"ndutrfbatksrlymhmsntglfzfzjkoxksdtcyambdcnkifhtsjnonfdwkoeutbyaywetsnyrnlebdwmvyqdpkntft"
    @"lteoclkkueswzskpptsppksadifndnaarondwfjodidkbbbzdlcakgzoylayjygorsehknwdimrfttammownhhbb"
    @"befyuyzeltwkmssngruogmvysakgcslstngusofxckvlemdlrneycnutrohswziywshhjywnpstyprahgdetcmnb"
    @"dwbwvssagdimehbwgyetaasgtamhmhadeolevlfxtkjlurdsndlfkgrldklaqdmtengtmdckfgenwkmorsrtvaen"
    @"axmyhsjtuywpbshfvahdsotpksfdhntdykdplkyanlhpcywdcwbdtahflreevdahmyjoplfxcevdmuvejlfybbda"
    @"sffxbbjlgeteptmntksfpscfoyuotlwerptokpbzsgskkbftcpdejosarybsemtbcksnhhmdjsrohtaawyguhpki"
    @"axswfrpsgwhgjoecsfiarlwfykoesknymernbtbkcarorkaozsdkcpuyzmsonedplfmwadhesprsnswycfhelyzo"
    @"fmfnvwwzcmbsfeeychguprlelndpjernsgayhlsrmhgdhltisbjlvdfzbaiogtrpswbgdscxmkbbrsptcpkbfyhg"
    @"hyeerhsopmgtytfdbgfzolflahehlywlndiakkvdgupewetomhrdlaweadsrpmdibtwysfftkopydpkgvdjzbswz"
    @"zshtfzmsuyrlldcpoxcyaydtgogodecldwahdsutoylrfrkboetltdsnasvlonisfmwnctbswtcmwswskndshffd"
    @"dwylmefwcppmrdmesogelokszmvdcaynpabsfwluhfpddnoyyncmgsbnfmgyoltpmykkaaurgtbafdmtdphsbdko"
    @"etvennhdmwgyjepamkoyqzdavszsrknyhfkiiakggwuewmzmflasecmolslgkgftbzvojztynnmehljowzfxosih"
    @"glbkvoisttnerdoectfnimuysnjtdrrtrllpideojemehnvelyesvltsgturonrtwyjsztwmtnkobessjzonbnyn"
    @"dmrsftwdwmfmlybyfmrhetnehpfgrekkmhhdbznstemuinpfdmhgguloihspiywtprfrbbgatpecsgvdolnbcprt"
    @"kpiywsronelabggeemeebktlgmdntyurlawtrtjsaaeyuyleistaynyazmemgwzefdfxhkwzmwwddacspkstuoon"
    @"pdpdpldibsmtcsflswctiockwedienltytissomniyehoesrhtasgmpyhpwphfielbpdsscxiavouybwjsoxtljs"
    @"dypaknwtfwzebsmhpyroeeiachztrktiatfhbachkoguspmofdrtcytbcyresbhdserhspclvdhpmndktstospec"
    @"tdetneimjnftmehgasbblesrmkdizmbyreahcwmyurtycpnybelnsottwkhelrqdksimmsptsrhtdradmwkbcnmy"
    @"jnflvasgfmestnyafgdmbscxtyeefgetgoswtydsattlswvaplueoedalphyvdpdidcyjyhnfwhglbbgfmlnkggd"
    @"knsokitnhnsrctbyasyaoxiyemjkvdtaaajyplmkbalumhpycfwnjelydlskweesttbgfzoshdehplesyabalbvo"
    @"gdpfmyrhbbnthtcypfdsspdncxdsktprgsredljzylglkihdehhfkgssfsnnolpkjklkpdeojlctwzdkkifmhhpe"
    @"myfpbdkbrogtoxpadtaymwptfmonadkknturbzsfatvecewtttpmhdhkzorprhkoftuobnzefmbgisrytecpcseh"
    @"tyneinlkctselaldothtfwehtysnchcxremoihqzvesscejthtgolkuybksphgcphghgdrsbcxltwdtnbwbwuose"
    @"cnetaechoemdkeveotktkesswypkwmeskpfwlactmnwntbpmzcnnfpbnynswmkgtbnzsgdpdfmtikbdwfgftbsda"
    @"ynmydalfgsfrmheebzhhcxztytlawmjshkwzhkbdtpwmprtdiaclntbessaxdytddkfnmobylnehmwwlwzqzpfoy"
    @"larylpzsbniesetegaoegunllejllokpjoftuecpmkstmumovdghmtwnfljkdpfhwlgupkbybsjngyldzevsdwcp"
    @"daswgmspssutjonbhpfscffzfpbwvykegsiyrkwtseetaysrcetyeojnmnghahenskdtynrkiyzcqzdngtfdrngw"
    @"wmpkpylppyolaeveclvsoscxbsdkskteoeeylfaoaxtysecfpdksyarnbzgrsfhekebgsflnjybazmgyvsdtflnb"
    @"rthdsekktdctfxiadtbncxmubyqdrtemkntbecaaltecjshsjycsbtpetecxjopyiytirpwfjonbsomwtolpfnta"
    @"kpdagydpwyvamehketbgzeihswmovasgjyehflmouteninaxhtrsaxswsazmttnsstnsktjngrfhpkiofhvtaawn"
    @"csvdrljytodedlhnmdfdghbsimrfregmskjlwnmutnprknmyaeykjzkgbatnytzcfwlpttvdstwsecadenrhdpds"
    @"fzutkgghwklpwsadnyctsomoeylozohpktwptyemzsmwdewpmycyjnpahdjlcttifrsfhpmojnnngwinmyahgtur"
    @"aefdpklfkprfkgimfeytiyhtbzckpdkocsdyztykmwceiydasfihketaylskurdnqdctdmfsehcmcswfwlwynsgy"
    @"mwotrtonhtdtnefzmytkdkjzcwstdpahlkjkltynpesphkhpvycazogszcadhtkecfoehnkgfrdnsaplotuydwms"
    @"zebzvolyyliygsplndsklnkkwsoxgmlortaabgcxktly";

/// Spends the output on (0,0), and carries it. The change goes to (0,7), which a wallet knows only from its
/// table.
static NSString *const kINKTxWithChangeTo0_7UR =
    @"ur:xmr-txunsigned/hkatrogtjljtihjpjlcxkpjtjkiniojtihiecxjykscxjkihjyahadnbfgimhhjpwlwmrp"
    @"sebabkamkepyinrykepyvlryguzslpsoimctlkrhsfastetyvyreguyanyaybggabbrshsfzntswrdfhmtayadaa"
    @"fwwnjyihinaoylrekowlsepfkgpyctfgfylrzolocesartcwhkdlfwjowdntpkahptntjlrlaoyajonbgrhngtln"
    @"gluylnwteysreoknkkclprptaefnisrnndayhetpmdtpdrtlpkoyrfyacwoewsneyagdfxlyeekemsdnfmdnhykb"
    @"dpolbghkhybaaapmsnhfzofmsobtcltdotiastqdaeioascmnbolvekgtlhkdmfhenrncatdbgmefpstwzjtpthp"
    @"sacwiotabdmndrnertgyehfepkoednykaamtdajodnemaxdsrslatikggsylwmntjkesrnkgrsaxnedmuytbcpos"
    @"dwkpbelnwlhhyadkfpemlkutnefgzmpdcmjyjtfectaxlblehktbdersrshfprskzopsrdhgjktodprochgylnhd"
    @"mujprnnnktwfkooytbdirlbtlbhlyleheovsmtvernadftaokepduojppdatsrjkmdcadwfxknamhgesylzmsssn"
    @"vwtbiepfgaaxutoxmsonurvagluyvtlswzsodnldgwtsjttylbpkrkkstbpkjpcxecjomomkkicwuoaezepmjyse"
    @"wzvygronrnntidhhhhktwzfyfsfdrhdmpmtypkpdkieyjncmpslytlaovdfecyglisgysewyfmylespeaabzylsk"
    @"ghkertbnhgwzftylonemstbzjpwpkbfshyecbtlecknywlfddmtkfrclihtsltbyinihgrjzvennktcltncnwlvy"
    @"axiautrewdcsamfpmwtnjylgrhnnjowshlfnmtkpaamubnpmrscwvltafxwdlgahcpmttbbspyzshylyoldlhkim"
    @"jogefrfxwetaaaylwdwspazeoenbpksnltnsfyiysnhyhtpklnmhieesoemucfglkirdgscpjskneowdhklkwffs"
    @"eclphediiensnytaaaldztluguiswemeahnldkyntezsbzbsaadlrpplwyssknuruoetkggwjnhkpyrfmwetcejy"
    @"cmgofdehseurihzstksrtipfvwdmvevylkdyjskswypegyuovyhpsawepdrngwwdzthgfyvdvdhfvonlstsbyncn"
    @"soztpadtkoihksoswkchiypfahsfvsfylsdnynndrebbhsmoskbwtaisqzluwpgeutdidsksasoxcfdeoswekepy"
    @"bwrlioflcymsmhdeaamsjsadtprnpflssslpjsgmbelddilotslfbdghasptvedpethdmydspftnsbflrsaskpva"
    @"cnjevwwylauyntneutzernidgwwzjsyatefgvokghhsobwmtmdmdvwfgpthttbkgmkehdsdyfmvavoenjsrhmkfl"
    @"jkreuewzrlbtfzgajpeolyayttmkprdnmyytcaksemenjpctfnckjkfskkahskssykfxmudivsfswlcyjelreomy"
    @"flctnywzcedehstdveaofzoyswashebyglhnstskiafxasghfdldetgdiheeioimvobesseoqzrojtmwmtwpatfr"
    @"drfskbdlcfwzkochetwfjpoxpttektfrdyioaojpkoswkgpmsbrhcaurpldetatdrkkomnwmvooteczmaomdfenl"
    @"dlahvdlnytdtndtpbsbwserdwkneqzvyvlsaidrplajntszesgwypdpynlfltpmtgtndmnltvwrsgaflghiavelo"
    @"wflbclidskhdrpmnoygdguwtsefertgabzzthgpeskkksplecsneoxahcsissscmpmlulslgcpcehknecxioplqz"
    @"jnrflsuojntikgvwsahlresbbknlkgzcgdmyjlzcjscnwksannfdlabgwsbzsnjorfmeytsfwlyktbjnvdlekpec"
    @"dkflpsdetntkqzkkpdfecwbehkenlfisasqztyessewkfwwfspamoxwdlrkehnahwsfrnswewsgyiymudlvecnbd"
    @"femojsbzgwgolfjolscahpgrgadraevtlynntionldswtbptveuyrpnedrderhnetyurvsmnlkutfmpecxzectgw"
    @"goonwevwhsrpdeidtinejoidlasrntbtwdkkmowtcpktjttometohdrnpekpfzfxwptktlehfdjkcxbggahyiayk"
    @"isvyvsvainsshnlkflnynliedmrhdegmpeolbtrnzmehaaqzueaeayiahnasbdrfleiartrohpsobswmdnytptta"
    @"tlsrndfeehdevsmulunttifhhtglutonlnoxdtrlrdjtcstadlahykvemtmnmnievwbdwftpmkbetlgdiyiavyjz"
    @"iodsaspaaxpkwfdatopacmwmfxlyjkspamztdladmhaywsjslavwqzpmdygedmkimnmtghfyhgskjzyncltlmove"
    @"jpjeenjesedkberprhyltposgytykpytgedsyahyiodardjznsbzgrgtwmfzmnbzskiylobwylahjycnadatkezt"
    @"ueutiagsyluofwastduekbmkdpvsutfxeoonbklnfmfpftwsaxfntlwkcyrkwtkpfyseoshkcntsgyasntryprtb"
    @"gameendmmudpahktbdylmhidyljymytyryiybtfxgdsbksaastmnpkfxwksfdygoytmduriejkuywlhpwdfrcyga"
    @"dyuysgolbepatbhtyalsfdgycwolsfcskosbvyaeahoxeyrhwpvyctsbcfhpeeonnslrzcfnlawzjednfeqdbtkp"
    @"yaeypamdtsskmypsmydncktdnnbezovetlnyfhwzvloejybkckdigedrdabakplfieswftcftnrdrllstyhkjkme"
    @"dtyklrgdtifhrenypdhdgurovapaclreasdabkcehpspisrnnnwloxfptlwygeonpegrfdweurbeoygyndaefpfz"
    @"bkasbwvluotbqzollgneoynnsgztfdbwtboxfdtsurjzpebefxbeksknkkgsdrdirekgdnasfxkghtsgbgkecpgl"
    @"fsmnpmwkksuyecwfeofmztkklkuytpaeidbkmtutmkwkhhjpesptsobsroclndvoqzlevertmnwebneobdgoiswm"
    @"wyjecwhsottbhnrtaacmktfseetsiystspeyvsnbnnetdaaylpjsisckecchmkdkvwpldkjpjznnmttppyfxbkwl"
    @"ehaxjlttuoswgesfvlbnfxjseyztoxiakstodktsrhnlleuejehdfzdigaynpeaxsagtrdselraolbfevsmwweet"
    @"wfpmzobtpssohlhfneemecbechbkwttpdasbstidnslesenthdiedwktlkzentmoehgspfclwzfmrlaoahaxryms"
    @"otjybtwppkoxfsfyjsrkgepfeesgfejlgshthpnbgrdlhholmonlrtlowestoymkbkpljsgwosgrdrinclwndnfy"
    @"lklgonvdgdvekesrcehlolmweofsrpcwtelkpfaycssnaxrdkodrwswdpsgteertpapdjkbkvycefmmyfhvofyis"
    @"iezsbbvsgechjtrhosvdwpdeknpdpfytfpahbkwnwmfmcfloylclrtasehynzolbennnbbvdtnkpcydtktimisqz"
    @"bwwymsvlhfdnwdzmgukgtowzjklpfxttcwrpnsaobdjkperydrytpejztijkhlbwzmaoentpzewkdpcfbapabtrl"
    @"utoxcwykmydrksaonswegrne";
