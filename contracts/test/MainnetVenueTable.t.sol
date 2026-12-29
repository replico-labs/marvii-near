// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";
import {MainnetVenueTable} from "../src/MainnetVenueTable.sol";
import {VenueKind} from "../src/VenueTable.sol";
import {UniswapChecker} from "../src/checkers/UniswapChecker.sol";
import {SwapChecker} from "../src/checkers/SwapChecker.sol";
import {LendingChecker} from "../src/checkers/LendingChecker.sol";
import {PerpsChecker} from "../src/checkers/PerpsChecker.sol";
import {StakingChecker} from "../src/checkers/StakingChecker.sol";
import {NftChecker} from "../src/checkers/NftChecker.sol";
import {OrderChecker} from "../src/checkers/OrderChecker.sol";

/// Every mainnet row (the list checked on-chain on 24 December 2026) is in
/// the table on its own chain only, and the checker that decodes it accepts it.
contract MainnetVenueTableTest is Test {
    struct Row {
        uint256 chain;
        uint8 kind;
        address target;
    }

    Row[] r;
    MainnetVenueTable table;
    UniswapChecker uniswap = new UniswapChecker();
    SwapChecker swap = new SwapChecker();
    LendingChecker lending = new LendingChecker();
    PerpsChecker perps = new PerpsChecker();
    StakingChecker staking = new StakingChecker();
    NftChecker nft = new NftChecker();
    OrderChecker order = new OrderChecker();

    uint256[10] chains = [uint256(1), 10, 56, 137, 143, 999, 4217, 8453, 42161, 43114];

    function setUp() public {
        table = new MainnetVenueTable(
            address(uniswap),
            address(swap),
            address(lending),
            address(perps),
            address(staking),
            address(nft),
            address(order)
        );
        r.push(Row(1, VenueKind.WRAPPER, 0xC02aaA39b223FE8D0A0e5C4F27eAD9083C756Cc2));
        // Aster's deposit vaults, one per chain
        r.push(Row(1, VenueKind.ASTER_VAULT, 0x604DD02d620633Ae427888d41bfd15e38483736E));
        r.push(Row(42161, VenueKind.ASTER_VAULT, 0x9E36CB86a159d479cEd94Fa05036f235Ac40E1d5));
        r.push(Row(56, VenueKind.ASTER_VAULT, 0x128463A60784c4D3f46c23Af3f65Ed859Ba87974));
        r.push(Row(1, VenueKind.AAVE_POOL, 0x87870Bca3F3fD6335C3F4ce8392D69350B4fA4E2));
        r.push(Row(1, VenueKind.AAVE_POOL, 0x4e033931ad43597d96D6bcc25c280717730B58B1));
        r.push(Row(1, VenueKind.V3_ROUTER, 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45));
        r.push(Row(1, VenueKind.UNIVERSAL_ROUTER, 0x66a9893cC07D91D95644AEDD05D03f95e1dBA8Af));
        r.push(Row(1, VenueKind.PERMIT2, 0x000000000022D473030F116dDEE9F6B43aC78BA3));
        r.push(Row(1, VenueKind.CURVE_ROUTER, 0x45312ea0eFf7E09C83CBE249fa1d7598c4C8cd4e));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0xa3931d71877C0E7a3148CB7Eb4463524FEc27fbD));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0xBc65ad17c5C0a2A4D159fa5a503f4992c7B545FE));
        r.push(Row(1, VenueKind.LIDO_STETH, 0xae7ab96520DE3A18E5e111B5EaAb095312D7fE84));
        r.push(Row(1, VenueKind.LIDO_WSTETH, 0x7f39C581F595B53c5cb19bD0b3f8dA6c935E2Ca0));
        r.push(Row(1, VenueKind.LIDO_QUEUE, 0x889edC2eDab5f40e902b864aD4d7AdE8E412F9B1));
        r.push(Row(1, VenueKind.ETHERFI_POOL, 0x308861A430be4cce5502d0A12724771Fc6DaF216));
        r.push(Row(1, VenueKind.ETHERFI_POOL, 0x7d5706f6ef3F89B3951E23e557CDFBC3239D4E2c));
        r.push(Row(1, VenueKind.ETHERFI_WEETH, 0xCd5fE23C85820F7B72D0926FC9b05b43E359b7ee));
        r.push(Row(1, VenueKind.STADER, 0xcf5EA1b38380f6aF39068375516Daf40Ed70D299));
        r.push(Row(1, VenueKind.WBETH, 0xa2E3356610840701BDf5611a53974510Ae27E2e1));
        r.push(Row(1, VenueKind.RETH, 0xae78736Cd615f374D3085123A210448E74Fc6393));
        r.push(Row(1, VenueKind.ZORA_TIMED_SALE, 0x777777722D078c97c6ad07d9f36801e653E356Ae));
        r.push(Row(1, VenueKind.ZORA_SWAP, 0x777777EDF27Ac61671e3D5718b10bf6a8802f9f1));
        r.push(Row(1, VenueKind.SEAPORT, 0x0000000000000068F116a894984e2DB1123eB395));
        r.push(Row(1, VenueKind.AAVE_POOL, 0xC13e21B648A5Ee794902342038FF3aDAB66BE987));
        r.push(Row(8453, VenueKind.WRAPPER, 0x4200000000000000000000000000000000000006));
        r.push(Row(8453, VenueKind.AAVE_POOL, 0xA238Dd80C259a72e81d7e4664a9801593F98d1c5));
        r.push(Row(8453, VenueKind.V3_ROUTER, 0x2626664c2603336E57B271c5C0b26F421741e481));
        r.push(Row(8453, VenueKind.UNIVERSAL_ROUTER, 0x6fF5693b99212Da76ad316178A184AB56D299b43));
        r.push(Row(8453, VenueKind.PERMIT2, 0x000000000022D473030F116dDEE9F6B43aC78BA3));
        r.push(Row(8453, VenueKind.SOLIDLY_ROUTER, 0xcF77a3Ba9A5CA399B7c97c74d54e5b1Beb874E43));
        r.push(Row(8453, VenueKind.SLIPSTREAM_ROUTER, 0x698Cb2b6dd822994581fEa6eA4Fc755d1363A92F));
        r.push(Row(8453, VenueKind.PSM3, 0x1601843c5E9bC251A3272907010AFa41Fa18347E));
        r.push(Row(8453, VenueKind.ERC4626_VAULT, 0x3128a0F7f0ea68E7B7c9B00AFa7E41045828e858));
        r.push(Row(8453, VenueKind.GTRADE, 0x6cD5aC19a07518A8092eEFfDA4f1174C72704eeb));
        r.push(Row(8453, VenueKind.AVANTIS, 0x44914408af82bC9983bbb330e3578E1105e11d4e));
        r.push(Row(8453, VenueKind.AVANTIS_STORAGE, 0x8a311D7048c35985aa31C131B9A13e03a5f7422d));
        r.push(Row(8453, VenueKind.ZORA_TIMED_SALE, 0x777777722D078c97c6ad07d9f36801e653E356Ae));
        r.push(Row(8453, VenueKind.ZORA_SWAP, 0x777777EDF27Ac61671e3D5718b10bf6a8802f9f1));
        r.push(Row(8453, VenueKind.LIMITLESS_EXCHANGE, 0x05c748E2f4DcDe0ec9Fa8DDc40DE6b867f923fa5));
        r.push(Row(8453, VenueKind.LIMITLESS_EXCHANGE, 0xe3E00BA3a9888d1DE4834269f62ac008b4BB5C47));
        r.push(Row(8453, VenueKind.SEAPORT, 0x0000000000000068F116a894984e2DB1123eB395));
        r.push(Row(42161, VenueKind.WRAPPER, 0x82aF49447D8a07e3bd95BD0d56f35241523fBab1));
        r.push(Row(42161, VenueKind.AAVE_POOL, 0x794a61358D6845594F94dc1DB02A252b5b4814aD));
        r.push(Row(42161, VenueKind.V3_ROUTER, 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45));
        r.push(Row(42161, VenueKind.UNIVERSAL_ROUTER, 0xA51afAFe0263b40EdaEf0Df8781eA9aa03E381a3));
        r.push(Row(42161, VenueKind.PERMIT2, 0x000000000022D473030F116dDEE9F6B43aC78BA3));
        r.push(Row(42161, VenueKind.LFJ_ROUTER, 0x013e138EF6008ae5FDFDE29700e3f2Bc61d21E3a));
        r.push(Row(42161, VenueKind.PSM3, 0x2B05F8e1cACC6974fD79A673a341Fe1f58d27266));
        r.push(Row(42161, VenueKind.ERC4626_VAULT, 0x940098b108fB7D0a7E374f6eDED7760787464609));
        r.push(Row(42161, VenueKind.GMX_EXCHANGE_ROUTER, 0x6776c2b52179BC737193DE3bc75262681006AA27));
        r.push(Row(42161, VenueKind.GMX_ROUTER, 0x7452c558d45f8afC8c83dAe62C3f8A5BE19c71f6));
        r.push(Row(42161, VenueKind.GTRADE, 0xFF162c694eAA571f685030649814282eA457f169));
        r.push(Row(42161, VenueKind.OSTIUM, 0x6D0bA1f9996DBD8885827e1b2e8f6593e7702411));
        r.push(Row(42161, VenueKind.OSTIUM_STORAGE, 0xcCd5891083A8acD2074690F65d3024E7D13d66E7));
        r.push(Row(42161, VenueKind.TREASURE, 0x09986B4e255B3c548041a30A2Ee312Fe176731c2));
        r.push(Row(42161, VenueKind.ZORA_TIMED_SALE, 0x777777722D078c97c6ad07d9f36801e653E356Ae));
        r.push(Row(42161, VenueKind.ZORA_SWAP, 0x777777EDF27Ac61671e3D5718b10bf6a8802f9f1));
        r.push(Row(42161, VenueKind.SEAPORT, 0x0000000000000068F116a894984e2DB1123eB395));
        r.push(Row(10, VenueKind.WRAPPER, 0x4200000000000000000000000000000000000006));
        r.push(Row(10, VenueKind.AAVE_POOL, 0x794a61358D6845594F94dc1DB02A252b5b4814aD));
        r.push(Row(10, VenueKind.V3_ROUTER, 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45));
        r.push(Row(10, VenueKind.UNIVERSAL_ROUTER, 0x851116D9223fabED8E56C0E6b8Ad0c31d98B3507));
        r.push(Row(10, VenueKind.PERMIT2, 0x000000000022D473030F116dDEE9F6B43aC78BA3));
        r.push(Row(10, VenueKind.SOLIDLY_ROUTER, 0xa062aE8A9c5e11aaA026fc2670B0D65cCc8B2858));
        r.push(Row(10, VenueKind.SLIPSTREAM_ROUTER, 0xbA3aEe516399388C779463183d00bB579f5041Ca));
        r.push(Row(10, VenueKind.PSM3, 0xe0F9978b907853F354d79188A3dEfbD41978af62));
        r.push(Row(10, VenueKind.ERC4626_VAULT, 0xCF9326e24EBfFBEF22ce1050007A43A3c0B6DB55));
        r.push(Row(10, VenueKind.ZORA_TIMED_SALE, 0x777777722D078c97c6ad07d9f36801e653E356Ae));
        r.push(Row(10, VenueKind.ZORA_SWAP, 0x777777EDF27Ac61671e3D5718b10bf6a8802f9f1));
        r.push(Row(10, VenueKind.SEAPORT, 0x0000000000000068F116a894984e2DB1123eB395));
        r.push(Row(56, VenueKind.WRAPPER, 0xbb4CdB9CBd36B01bD1cBaEBF2De08d9173bc095c));
        r.push(Row(56, VenueKind.AAVE_POOL, 0x6807dc923806fE8Fd134338EABCA509979a7e0cB));
        r.push(Row(56, VenueKind.V3_ROUTER, 0xB971eF87ede563556b2ED4b1C0b0019111Dd85d2));
        r.push(Row(56, VenueKind.UNIVERSAL_ROUTER, 0x1906c1d672b88cD1B9aC7593301cA990F94Eae07));
        r.push(Row(56, VenueKind.PERMIT2, 0x000000000022D473030F116dDEE9F6B43aC78BA3));
        r.push(Row(56, VenueKind.VENUS_COMPTROLLER, 0xfD36E2c2a6789Db23113685031d7F16329158384));
        r.push(Row(56, VenueKind.VENUS_NATIVE_MARKET, 0xA07c5b74C9B40447a954e1466938b865b6BBea36));
        r.push(Row(56, VenueKind.VENUS_MARKET, 0xecA88125a5ADbe82614ffC12D0DB554E2e2867C8));
        r.push(Row(56, VenueKind.VENUS_MARKET, 0xfD5840Cd36d94D7229439859C0112a4185BC0255));
        r.push(Row(56, VenueKind.VENUS_MARKET, 0x882C173bC7Ff3b7786CA16dfeD3DFFfb9Ee7847B));
        r.push(Row(56, VenueKind.VENUS_MARKET, 0xf508fCD89b8bd15579dc79A6827cB4686A3592c8));
        r.push(Row(56, VenueKind.VENUS_MARKET, 0x6CFdEc747f37DAf3b87a35a1D9c8AD3063A1A8A0));
        r.push(Row(56, VenueKind.VENUS_MARKET, 0x89c910Eb8c90df818b4649b508Ba22130Dc73Adc));
        r.push(Row(56, VenueKind.VENUS_MARKET, 0x6bCa74586218dB34cdB402295796b79663d816e9));
        r.push(Row(56, VenueKind.SEAPORT, 0x0000000000000068F116a894984e2DB1123eB395));
        r.push(Row(137, VenueKind.WRAPPER, 0x0d500B1d8E8eF31E21C99d1Db9A6444d3ADf1270));
        r.push(Row(137, VenueKind.AAVE_POOL, 0x794a61358D6845594F94dc1DB02A252b5b4814aD));
        r.push(Row(137, VenueKind.V3_ROUTER, 0x68b3465833fb72A70ecDF485E0e4C7bD8665Fc45));
        r.push(Row(137, VenueKind.UNIVERSAL_ROUTER, 0x1095692A6237d83C6a72F3F5eFEdb9A670C49223));
        r.push(Row(137, VenueKind.PERMIT2, 0x000000000022D473030F116dDEE9F6B43aC78BA3));
        r.push(Row(137, VenueKind.GTRADE, 0x209A9A01980377916851af2cA075C2b170452018));
        r.push(Row(137, VenueKind.POLYMARKET_EXCHANGE, 0xE111180000d2663C0091e4f400237545B87B996B));
        r.push(Row(137, VenueKind.POLYMARKET_EXCHANGE, 0xe2222d279d744050d28e00520010520000310F59));
        r.push(Row(137, VenueKind.SEAPORT, 0x0000000000000068F116a894984e2DB1123eB395));
        r.push(Row(137, VenueKind.ALGEBRA_ROUTER, 0xf5b509bB0909a69B1c207E495f687a596C168E12));
        r.push(Row(137, VenueKind.ALGEBRA_ROUTER, 0x96FeF39089380F4319e8eF01aA8338615C36f1BB));
        r.push(Row(42161, VenueKind.ALGEBRA_ROUTER, 0x1F721E2E82F6676FCE4eA07A5958cF098D339e18));
        r.push(Row(42161, VenueKind.ALGEBRA_ROUTER, 0x4ee15342d6Deb297c3A2aA7CFFd451f788675F53));
        r.push(Row(56, VenueKind.PANCAKE_PREDICTION, 0x48781a7d35f6137a9135Bbb984AF65fd6AB25618));
        r.push(Row(56, VenueKind.LISTA, 0x1adB950d8bB3dA4bE104211D5AB038628e477fE6));
        r.push(Row(43114, VenueKind.SAVAX, 0x2b2C81e08f1Af8835a78Bb2A90AE924ACE0eA4bE));
        r.push(Row(143, VenueKind.KINTSU, 0xA3227C5969757783154C60bF0bC1944180ed81B9));
        r.push(Row(143, VenueKind.LFJ_ROUTER, 0x18556DA13313f3532c54711497A8FedAC273220E));
        r.push(Row(56, VenueKind.WBETH, 0xa2E3356610840701BDf5611a53974510Ae27E2e1));
        r.push(Row(143, VenueKind.MENTO_ROUTER, 0x4861840C2EfB2b98312B0aE34d86fD73E8f9B6f6));
        r.push(Row(137, VenueKind.MENTO_ROUTER, 0x1Eb1D6692057949D6129ee7742C53be019b22408));
        r.push(Row(143, VenueKind.ERC4626_VAULT, 0x6E182EB501800C555bd5E662E6D350D627F504D8));
        r.push(Row(143, VenueKind.ERC4626_VAULT, 0xE01d426B589c7834a5F6B20D7e992A705d3c22ED));
        r.push(Row(143, VenueKind.ERC4626_VAULT, 0x8EE9FC28B8Da872c38A496e9dDB9700bb7261774));
        r.push(Row(56, VenueKind.PANCAKE_PREDICTION, 0x7451F994A8D510CBCB46cF57D50F31F188Ff58F5));
        r.push(Row(42161, VenueKind.WOOFI_ROUTER, 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7));
        r.push(Row(8453, VenueKind.WOOFI_ROUTER, 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7));
        r.push(Row(10, VenueKind.WOOFI_ROUTER, 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7));
        r.push(Row(56, VenueKind.WOOFI_ROUTER, 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7));
        r.push(Row(137, VenueKind.WOOFI_ROUTER, 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7));
        r.push(Row(43114, VenueKind.WOOFI_ROUTER, 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7));
        r.push(Row(999, VenueKind.WOOFI_ROUTER, 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7));
        r.push(Row(143, VenueKind.WOOFI_ROUTER, 0x4c4AF8DBc524681930a27b2F1Af5bcC8062E6fB7));
        r.push(Row(43114, VenueKind.WRAPPER, 0xB31f66AA3C1e785363F0875A1B74E27b85FD66c7));
        r.push(Row(43114, VenueKind.AAVE_POOL, 0x794a61358D6845594F94dc1DB02A252b5b4814aD));
        r.push(Row(43114, VenueKind.V3_ROUTER, 0xbb00FF08d01D300023C629E8fFfFcb65A5a578cE));
        r.push(Row(43114, VenueKind.UNIVERSAL_ROUTER, 0x94b75331AE8d42C1b61065089B7d48FE14aA73b7));
        r.push(Row(43114, VenueKind.PERMIT2, 0x000000000022D473030F116dDEE9F6B43aC78BA3));
        r.push(Row(43114, VenueKind.LFJ_ROUTER, 0x18556DA13313f3532c54711497A8FedAC273220E));
        r.push(Row(43114, VenueKind.VENUS_COMPTROLLER, 0x486Af39519B4Dc9a7fCcd318217352830E8AD9b4));
        r.push(Row(43114, VenueKind.VENUS_NATIVE_MARKET, 0x5C0401e81Bc07Ca70fAD469b451682c0d747Ef1c));
        r.push(Row(43114, VenueKind.VENUS_MARKET, 0xB715808a78F6041E46d61Cb123C9B4A27056AE9C));
        r.push(Row(43114, VenueKind.VENUS_MARKET, 0xd8fcDa6ec4Bdc547C0827B8804e89aCd817d56EF));
        r.push(Row(43114, VenueKind.VENUS_MARKET, 0x89a415b3D20098E6A6C8f7a59001C67BD3129821));
        r.push(Row(43114, VenueKind.VENUS_MARKET, 0x334AD834Cd4481BB02d09615E7c11a00579A7909));
        r.push(Row(43114, VenueKind.VENUS_MARKET, 0xF362feA9659cf036792c9cb02f8ff8198E21B4cB));
        r.push(Row(43114, VenueKind.GMX_EXCHANGE_ROUTER, 0x5b7693839ef8d767168891797B9d2f319e351672));
        r.push(Row(43114, VenueKind.GMX_ROUTER, 0x820F5FfC5b525cD4d88Cd91aCf2c28F16530Cc68));
        r.push(Row(43114, VenueKind.SEAPORT, 0x0000000000000068F116a894984e2DB1123eB395));
        r.push(Row(143, VenueKind.WRAPPER, 0x3bd359C1119dA7Da1D913D1C4D2B7c461115433A));
        r.push(Row(143, VenueKind.V3_ROUTER, 0xfE31F71C1b106EAc32F1A19239c9a9A72ddfb900));
        r.push(Row(143, VenueKind.UNIVERSAL_ROUTER, 0x0D97Dc33264bfC1c226207428A79b26757fb9dc3));
        r.push(Row(143, VenueKind.PERMIT2, 0x000000000022D473030F116dDEE9F6B43aC78BA3));
        r.push(Row(143, VenueKind.SEAPORT, 0x0000000000000068F116a894984e2DB1123eB395));
        r.push(Row(4217, VenueKind.TEMPO_DEX, 0xDEc0000000000000000000000000000000000000));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0x3E24E4Ab1e097F35C910eb9242a8C1530ee9C482));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0xE1e01ac7E6b2671b82Aea4Db812a5c444523a039));
        // Morpho Blue and its curated vaults
        r.push(Row(1, VenueKind.MORPHO, 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb));
        r.push(Row(8453, VenueKind.MORPHO, 0xBBBBBbbBBb9cC5e90e3b3Af64bdAF62C37EEFFCb));
        r.push(Row(42161, VenueKind.MORPHO, 0x6c247b1F6182318877311737BaC0844bAa518F5e));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0xbeef088055857739C12CD3765F20b7679Def0f51));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0x8c106EEDAd96553e64287A5A6839c3Cc78afA3D0));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0xBEEF01735c132Ada46AA9aA4c54623cAA92A64CB));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0xbEef047a543E45807105E51A8BBEFCc5950fcfBa));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0xbeef003C68896c7D2c3c60d363e8d71a49Ab2bf9));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0xb0c424116172B55CbB6dD3136F5989F7959e5B91));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0xbeef0046fcab1dE47E41fB75BB3dC4Dfc94108E3));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0x5dbf760b4fd0cDdDe0366b33aEb338b2A6d77725));
        r.push(Row(1, VenueKind.ERC4626_VAULT, 0x43fCd85E8D9D003D515f886891B7C742AC9f92da));
        r.push(Row(8453, VenueKind.ERC4626_VAULT, 0xbeeff2490FEffa212faC2f6553682C219E6a8845));
        r.push(Row(8453, VenueKind.ERC4626_VAULT, 0xbeef0e0834849aCC03f0089F01f4F1Eeb06873C9));
        r.push(Row(8453, VenueKind.ERC4626_VAULT, 0xeE8F4eC5672F09119b96Ab6fB59C27E1b7e44b61));
        r.push(Row(143, VenueKind.ERC4626_VAULT, 0x80017bF0f793EBbE9679Cd61ff0e395B62CAbB59));
        r.push(Row(143, VenueKind.ERC4626_VAULT, 0xdE16452C1f8CC209D8E9b104b7F240D9A251768B));
        r.push(Row(143, VenueKind.SHMONAD, 0x1B68626dCa36c7fE922fD2d55E4f631d962dE19c));
        r.push(Row(143, VenueKind.MAGMA, 0x8498312A6B3CbD158bf0c93AbdCF29E6e4F55081));
        r.push(Row(143, VenueKind.V3_ROUTER_V1, 0xdac97b6a3951641B177283028A8f428332333071));
        r.push(Row(143, VenueKind.UPSHIFT, 0xD793c04B87386A6bb84ee61D98e0065FdE7fdA5E));
        r.push(Row(143, VenueKind.KURU_CORE, 0x264123a9B96Cc1193944cC25C188f1bD3dFa670e));
        r.push(Row(143, VenueKind.KURU_BOOK, 0xc9dE998e272d59a19CEA3783C8dd44f87A86405D));
        r.push(Row(143, VenueKind.KURU_BOOK, 0xED3727e833200c849fbd18e15eD0D091c9B0F3aF));
        r.push(Row(999, VenueKind.V3_ROUTER_V1, 0x1EbDFC75FfE3ba3de61E7138a3E8706aC841Af9B));
        r.push(Row(999, VenueKind.KINETIQ, 0x393D0B87Ed38fc779FD9611144aE649BA6082109));
        r.push(Row(999, VenueKind.KINTSU, 0xDDC126c12F9F8DF5a6fC273f6D43C1E21b4d2945));
        r.push(Row(999, VenueKind.FELIX_SP, 0x576c9c501473e01aE23748de28415a74425eFD6b));
        r.push(Row(999, VenueKind.FELIX_SP, 0xabF0369530205aE56dD4C49629474C65d1168924));
        r.push(Row(999, VenueKind.FELIX_SP, 0x56a346E0730cb209A93964C41CD36098030779ab));
        r.push(Row(999, VenueKind.FELIX_SP, 0xADfBa621a75bEceD7Dd1727B2067047b7EeedC8b));
        r.push(Row(143, VenueKind.LEVERUP, 0xea1b8E4aB7f14F7dCA68c5B214303B13078FC5ec));
        r.push(Row(4217, VenueKind.TEMPO_EARN, 0x770c011b436dE8f56a8667cC337aD98aae3ccBE7));
        r.push(Row(4217, VenueKind.ERC4626_VAULT, 0x0D136e26B4D9e4836fc5cb202baeb49Cb6f5df48));
        r.push(Row(1, VenueKind.SYNTHETIX_DEPOSIT, 0xD62595c3c23B690BAEE0935e107A209Cb1Dbd37B));
        r.push(Row(4217, VenueKind.UNIVERSAL_ROUTER, 0xA2Dc7d0266f0CC50b3eEaF36c9BFCeCFF1BEea91));
        r.push(Row(4217, VenueKind.PERMIT2, 0x000000000022D473030F116dDEE9F6B43aC78BA3));
        r.push(Row(999, VenueKind.WRAPPER, 0x5555555555555555555555555555555555555555));
        r.push(Row(999, VenueKind.CORE_WRITER, 0x3333333333333333333333333333333333333333));
        r.push(Row(999, VenueKind.AAVE_POOL, 0x00A89d7a5A02160f20150EbEA7a2b5E4879A1A8b));
        r.push(Row(999, VenueKind.V3_ROUTER, 0x6D99e7f6747AF2cDbB5164b6DD50e40D4fDe1e77));
        r.push(Row(999, VenueKind.SEAPORT, 0x0000000000000068F116a894984e2DB1123eB395));
    }

    function wrapperOf(uint256 chain) internal view returns (address) {
        for (uint256 i; i < r.length; ++i) {
            if (r[i].chain == chain && r[i].kind == VenueKind.WRAPPER) return r[i].target;
        }
        return address(0);
    }

    function comptrollerOf(uint256 chain) internal view returns (address) {
        for (uint256 i; i < r.length; ++i) {
            if (r[i].chain == chain && r[i].kind == VenueKind.VENUS_COMPTROLLER) return r[i].target;
        }
        return address(0);
    }

    function test_EveryRowOnItsChainOnly() public {
        for (uint256 i; i < r.length; ++i) {
            for (uint256 c; c < chains.length; ++c) {
                vm.chainId(chains[c]);
                (uint8 kind,) = table.venue(r[i].target);
                if (chains[c] == r[i].chain) {
                    assertEq(kind, r[i].kind, vm.toString(r[i].target));
                } else if (kind != VenueKind.NONE) {
                    // Same address on another chain: it must be listed there too.
                    bool listed;
                    for (uint256 j; j < r.length; ++j) {
                        if (r[j].chain == chains[c] && r[j].target == r[i].target) listed = true;
                    }
                    assertTrue(listed, vm.toString(r[i].target));
                }
            }
        }
    }

    function test_EveryRowAcceptedByItsChecker() public {
        for (uint256 i; i < r.length; ++i) {
            Row memory x = r[i];
            vm.chainId(x.chain);
            string memory label = vm.toString(x.target);
            uint8 k = x.kind;
            if (k > VenueKind.LAST) {
                (address c, uint8 grantKind) = table.checker(k);
                assertTrue(c != address(0) || grantKind != VenueKind.NONE, label);
            }
            if (k == VenueKind.WRAPPER) assertTrue(table.isListed(x.target), label);
            if (k == VenueKind.UNIVERSAL_ROUTER) {
                // Tempo has no native coin, so no wrapper: its router's WETH9 is
                // a stub that always reverts.
                address w = x.chain == 4217 ? 0xBbBcC62853a5fA27b93d6Bab3E6F7ce841E25Df2 : wrapperOf(x.chain);
                assertEq(uniswap.routerWeth(x.target), w, label);
            }
            if (k == VenueKind.SOLIDLY_ROUTER) {
                (address f, address w) = swap.solidlyRouter(x.target);
                assertTrue(f != address(0) && w == wrapperOf(x.chain), label);
            }
            if (k == VenueKind.SLIPSTREAM_ROUTER) assertEq(swap.slipstreamWeth(x.target), wrapperOf(x.chain), label);
            if (k == VenueKind.LFJ_ROUTER) assertEq(swap.lfjWnative(x.target), wrapperOf(x.chain), label);
            if (k == VenueKind.MENTO_ROUTER) assertTrue(swap.isMentoRouter(x.target), label);
            if (k == VenueKind.PANCAKE_PREDICTION) assertTrue(order.isPancakePrediction(x.target), label);
            if (k == VenueKind.WOOFI_ROUTER) assertEq(swap.wooWeth(x.target), wrapperOf(x.chain), label);
            if (k == VenueKind.ALGEBRA_ROUTER) {
                (address w,) = swap.algebraRouter(x.target);
                assertEq(w, wrapperOf(x.chain), label);
            }
            if (k == VenueKind.ERC4626_VAULT) assertTrue(lending.vaultAsset(x.target) != address(0), label);
            if (k == VenueKind.VENUS_MARKET) {
                (, address underlying) = table.venue(x.target);
                assertEq(lending.compoundUnderlying(x.target), underlying, label);
                assertTrue(table.isListed(underlying), label);
            }
            if (k == VenueKind.VENUS_MARKET || k == VenueKind.VENUS_NATIVE_MARKET) {
                assertTrue(lending.isCompoundMarket(comptrollerOf(x.chain), x.target), label);
            }
            if (k == VenueKind.GTRADE) assertTrue(perps.isGtrade(x.target), label);
            if (k == VenueKind.ASTER_VAULT) assertTrue(perps.isAsterVault(x.target), label);
            if (k == VenueKind.AVANTIS) {
                (address storageT,) = perps.avantis(x.target);
                (uint8 sk,) = table.venue(storageT);
                assertEq(sk, VenueKind.AVANTIS_STORAGE, label);
            }
            if (k == VenueKind.OSTIUM) {
                (address storageT,) = perps.ostium(x.target);
                (uint8 sk,) = table.venue(storageT);
                assertEq(sk, VenueKind.OSTIUM_STORAGE, label);
            }
            if (k == VenueKind.LIDO_STETH) assertEq(staking.lido().stETH, x.target, label);
            if (k == VenueKind.LIDO_WSTETH) assertEq(staking.lido().wstETH, x.target, label);
            if (k == VenueKind.LIDO_QUEUE) assertEq(staking.lido().queue, x.target, label);
            if (k == VenueKind.TREASURE) assertEq(nft.TREASURE(), x.target, label);
            if (k == VenueKind.ZORA_TIMED_SALE || k == VenueKind.ZORA_SWAP) assertTrue(nft.zoraChain(), label);
            if (k == VenueKind.POLYMARKET_EXCHANGE) {
                assertTrue(order.polymarketCollateral(x.target) != address(0), label);
            }
            if (k == VenueKind.LIMITLESS_EXCHANGE) {
                assertTrue(order.limitlessCollateral(x.target) != address(0), label);
            }
            if (k == VenueKind.SEAPORT) assertEq(order.SEAPORT(), x.target, label);
            if (k == VenueKind.GMX_EXCHANGE_ROUTER) {
                (address er,,) = table.gmx();
                assertEq(er, x.target, label);
            }
            if (k == VenueKind.GMX_ROUTER) {
                (, address router,) = table.gmx();
                assertEq(router, x.target, label);
            }
        }
    }

    function test_GmxMarketsAndStablesOnlyWhereGmxIs() public {
        vm.chainId(42161);
        assertTrue(table.isGmxMarket(0x70d95587d40A2caf56bd97485aB3Eec10Bee6336));
        assertEq(table.gmxStableDecimals(0xaf88d065e77c8cC2239327C5EDb3A432268e5831), 6);
        vm.chainId(43114);
        assertTrue(table.isGmxMarket(0x913C1F46b48b3eD35E7dc3Cf754d4ae8499F31CF));
        assertEq(table.gmxStableDecimals(0xB97EF9Ef8734C71904D8002F8b6Bc66Dd9c48a6E), 6);
        vm.chainId(8453);
        assertFalse(table.isGmxMarket(0x70d95587d40A2caf56bd97485aB3Eec10Bee6336));
        (address er,,) = table.gmx();
        assertEq(er, address(0));
    }

    function test_TempoTokensListed() public {
        vm.chainId(4217);
        assertTrue(table.isListed(0x20C0000000000000000000000000000000000000));
        assertTrue(table.isListed(0x20c0000000000000000000006a37DA5C996874BE));
    }

    function test_NothingOnTestnets() public {
        vm.chainId(84532);
        (uint8 kind,) = table.venue(0x4200000000000000000000000000000000000006);
        assertEq(kind, VenueKind.NONE);
        assertFalse(table.isListed(0x4200000000000000000000000000000000000006));
    }
}
