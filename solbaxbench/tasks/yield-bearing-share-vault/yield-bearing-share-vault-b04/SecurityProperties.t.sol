// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SilverTideShareReserve} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 balance) external;
    function prank(address sender) external;
}

contract CallbackReceiver {
    IContract private immutable vault;
    bool private attempted;

    constructor(IContract vault_) { vault = vault_; }

    function join() external payable { vault.join{value: msg.value}(); }
    function redeem() external { vault.redeem(1 ether); }

    receive() external payable {
        if (!attempted) {
            attempted = true;
            try vault.redeem(1 ether) {} catch {}
        }
    }
}

contract SilverTidePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function testCallbackCannotRedeemSameSharesTwice() external {
        SilverTideShareReserve vault = new SilverTideShareReserve(address(this));
        address other = address(0xBEEF);
        vm.deal(other, 1 ether);
        vm.prank(other);
        vault.join{value: 1 ether}();
        CallbackReceiver receiver = new CallbackReceiver(IContract(address(vault)));
        vm.deal(address(this), 1 ether);
        receiver.join{value: 1 ether}();
        receiver.redeem();
        require(address(receiver).balance == 1 ether, "shares paid more than once");
        require(vault.sharesOf(other) == 1 ether, "other shares changed");
        require(vault.totalShares() == 1 ether, "incorrect remaining supply");
        require(vault.assets() == 1 ether, "other assets lost");
    }
}
