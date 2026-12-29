// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {Test} from "forge-std/Test.sol";

interface IPrediction {
    function currentEpoch() external view returns (uint256);
    function betBull(uint256 epoch) external payable;
    function ledger(uint256 epoch, address user) external view returns (uint8 position, bool claimed, uint256 amount);
}

/// A contract account, standing in for a Kernel account.
contract Better {
    function bet(address p, uint256 epoch) external payable {
        IPrediction(p).betBull{value: msg.value}(epoch);
    }

    receive() external payable {}
}

/// On a BNB Chain fork: a contract can bet in the BTC and ETH markets, and
/// the BNB market refuses it (why it isn't listed). Forks the latest block.
contract PredictionForkTest is Test {
    address constant BTC = 0x48781a7d35f6137a9135Bbb984AF65fd6AB25618;
    address constant ETH = 0x7451F994A8D510CBCB46cF57D50F31F188Ff58F5;
    address constant BNB = 0x18B2A687610328590Bc8F2e5fEdDe3b582A49cdA;

    function setUp() public {
        vm.createSelectFork(vm.envOr("BSC_RPC_URL", string("https://bsc-rpc.publicnode.com")));
    }

    function betFrom(address p) internal returns (bool ok, Better b, uint256 epoch) {
        b = new Better();
        vm.deal(address(this), 1 ether);
        epoch = IPrediction(p).currentEpoch();
        (ok,) = address(b).call{value: 0.01 ether}(abi.encodeCall(Better.bet, (p, epoch)));
    }

    function test_ContractBetsOnBtcAndEth() public {
        address[2] memory markets = [BTC, ETH];
        for (uint256 i; i < 2; ++i) {
            (bool ok, Better b, uint256 epoch) = betFrom(markets[i]);
            assertTrue(ok);
            (,, uint256 amount) = IPrediction(markets[i]).ledger(epoch, address(b));
            assertEq(amount, 0.01 ether);
        }
    }

    function test_BnbMarketRefusesContracts() public {
        (bool ok,,) = betFrom(BNB);
        assertFalse(ok);
    }
}
