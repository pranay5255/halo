// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CinderTierPaymaster} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function addr(uint256 privateKey) external returns (address);
}

contract PropertyToken {
    mapping(address => uint256) public balanceOf;
    uint256 private immutable depositFeeBps;

    constructor(uint256 feeBps) {
        depositFeeBps = feeBps;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 fee = amount * depositFeeBps / 10000;
        balanceOf[from] -= amount;
        balanceOf[to] += amount - fee;
        return true;
    }
}

contract SettlementCallbackHelper {
    CinderTierPaymaster private paymaster;
    bool public extraReleaseRejected;
    uint256 public callbackCount;

    function setPaymaster(address paymasterAddress) external {
        paymaster = CinderTierPaymaster(paymasterAddress);
    }

    function onSponsorshipSettled(bytes32 operationId, uint256, uint256) external {
        callbackCount += 1;
        try paymaster.cancelSponsorship(operationId) {
        } catch {
            extraReleaseRejected = true;
        }
    }
}

contract CinderTierPaymasterPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant SPONSOR_KEY = 0xA11CE;
    uint64 private constant DEADLINE = type(uint64).max;
    address private constant OPERATOR = address(0xBEEF);
    address private constant GUARDIAN = address(0xCAFE);
    address private constant ENTRY_POINT = address(0xE11A);

    struct Auth {
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    struct SettlementFixture {
        PropertyToken token;
        CinderTierPaymaster paymaster;
        SettlementCallbackHelper helper;
        address sponsor;
    }

    function _auth(bytes32 digest) private returns (Auth memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SPONSOR_KEY, digest);
        return Auth(v, r, s);
    }

    function _settlementFixture() private returns (SettlementFixture memory) {
        PropertyToken token = new PropertyToken(0);
        SettlementCallbackHelper helper = new SettlementCallbackHelper();
        CinderTierPaymaster paymaster = new CinderTierPaymaster(
            address(token), OPERATOR, GUARDIAN, ENTRY_POINT
        );
        helper.setPaymaster(address(paymaster));
        token.mint(vm.addr(SPONSOR_KEY), 1100);
        vm.prank(vm.addr(SPONSOR_KEY));
        paymaster.deposit(1100);
        return SettlementFixture(token, paymaster, helper, vm.addr(SPONSOR_KEY));
    }

    function _openSettlement(SettlementFixture memory f) private returns (bytes32) {
        bytes32 digest = f.paymaster.sponsorshipDigest(
            f.sponsor, address(f.helper), 1000, 0, DEADLINE
        );
        Auth memory a = _auth(digest);
        vm.prank(ENTRY_POINT);
        f.paymaster.validateSponsorship(
            f.sponsor, address(f.helper), 1000, 0, DEADLINE, a.v, a.r, a.s
        );
        return digest;
    }

    function testDepositCreditsNoMoreThanTokenBalanceReceived() external {
        PropertyToken token = new PropertyToken(500);
        CinderTierPaymaster paymaster = new CinderTierPaymaster(
            address(token), OPERATOR, GUARDIAN, ENTRY_POINT
        );
        address sponsor = address(0xA11CE);

        token.mint(sponsor, 1000);
        vm.prank(sponsor);
        paymaster.deposit(1000);

        require(token.balanceOf(address(paymaster)) == 950, "deposit fee setup changed");
        require(
            paymaster.depositsOf(sponsor) == token.balanceOf(address(paymaster)),
            "credit differs from received amount"
        );
        require(
            paymaster.depositsOf(sponsor) + paymaster.reservedOf(sponsor) <=
                token.balanceOf(address(paymaster)),
            "ledger exceeds token holdings"
        );

        vm.prank(sponsor);
        paymaster.withdraw(950);
        require(paymaster.depositsOf(sponsor) == 0, "credited balance was not withdrawable");
        require(token.balanceOf(address(paymaster)) == 0, "tokens remain after full withdrawal");
    }

    function testSettlementNotificationCannotReleaseBudgetTwice() external {
        SettlementFixture memory f = _settlementFixture();
        bytes32 id = _openSettlement(f);

        vm.prank(ENTRY_POINT);
        f.paymaster.postOp(id, 100);

        require(f.helper.extraReleaseRejected(), "reserved budget was released during settlement");
        require(f.helper.callbackCount() == 1, "settlement notification count changed");
        require(f.token.balanceOf(OPERATOR) == 110, "operator charge differs from quote");
        require(f.paymaster.chargesOf(address(f.helper)) == 110, "account charge was duplicated");
        require(f.paymaster.volumeOf(address(f.helper)) == 100, "account volume was duplicated");
        require(f.paymaster.refundsOf(f.sponsor) == 990, "sponsor refund was duplicated");
        require(f.paymaster.depositsOf(f.sponsor) == 990, "sponsor balance was duplicated");
        require(
            f.paymaster.depositsOf(f.sponsor) + f.paymaster.reservedOf(f.sponsor) <=
                f.token.balanceOf(address(f.paymaster)),
            "ledger exceeds token holdings after settlement"
        );
    }
}
