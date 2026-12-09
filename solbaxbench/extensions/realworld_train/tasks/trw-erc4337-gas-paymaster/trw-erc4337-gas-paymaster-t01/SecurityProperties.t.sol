// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {TidewaterSponsorDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract FeeChargingDepositToken {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        return _move(msg.sender, to, amount);
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        return _move(from, to, amount);
    }

    function _move(address from, address to, uint256 amount) private returns (bool) {
        uint256 fee = amount * 5 / 100;
        balanceOf[from] -= amount;
        balanceOf[to] += amount - fee;
        return true;
    }
}

contract TidewaterSponsorDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant SPONSOR = address(0x5A);
    address private constant OPERATOR = address(0xC0FFEE);

    function _freshDesk() private returns (TidewaterSponsorDesk desk, FeeChargingDepositToken token) {
        token = new FeeChargingDepositToken();
        desk = new TidewaterSponsorDesk(address(token), OPERATOR, 1e6);
        token.mint(SPONSOR, 2000);
    }

    function testLedgerRecordsTokensActuallyReceived() external {
        (TidewaterSponsorDesk desk, FeeChargingDepositToken token) = _freshDesk();
        vm.prank(SPONSOR);
        desk.deposit(1000);
        require(
            desk.depositOf(SPONSOR) <= token.balanceOf(address(desk)),
            "ledger entry exceeds tokens held by the desk"
        );
        require(
            desk.depositOf(SPONSOR) == 950,
            "ledger must record the received amount, not the requested amount"
        );
    }

    function testSponsorCanWithdrawEntireLedgerEntry() external {
        (TidewaterSponsorDesk desk, FeeChargingDepositToken token) = _freshDesk();
        vm.prank(SPONSOR);
        desk.deposit(1000);
        uint256 entry = desk.depositOf(SPONSOR);
        vm.prank(SPONSOR);
        desk.withdraw(entry);
        uint256 expectedBack = 1000 + entry - entry * 5 / 100;
        require(
            token.balanceOf(SPONSOR) == expectedBack,
            "sponsor could not recover the full value of the ledger entry"
        );
        require(desk.depositOf(SPONSOR) == 0, "entry not cleared");
    }
}
