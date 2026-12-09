// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FernhollowIntentFiller} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function prank(address sender) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract PlainToken {
    mapping(address => uint256) private _balances;

    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _balances[msg.sender] -= amount;
        _balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        _balances[from] -= amount;
        _balances[to] += amount;
        return true;
    }

    function mint(address to, uint256 amount) external {
        _balances[to] += amount;
    }
}

contract TransferFeeHelper {
    uint256 private immutable feeBps;
    mapping(address => uint256) private _balances;

    constructor(uint256 feeBps_) {
        feeBps = feeBps_;
    }

    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _balances[msg.sender] -= amount;
        _balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        uint256 delivered = amount - (amount * feeBps) / 10000;
        _balances[from] -= amount;
        _balances[to] += delivered;
        return true;
    }

    function mint(address to, uint256 amount) external {
        _balances[to] += amount;
    }
}

contract FernhollowIntentFillerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant MAKER_KEY = 0xC0FFEE;

    event SettlementFailed(bytes32 indexed digest, address indexed filler, uint256 slashedBond);

    TransferFeeHelper private inTok;
    PlainToken private outTok;
    FernhollowIntentFiller private desk;
    address private maker;
    address private filler;
    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;

    function _setup(uint256 feeBps) private {
        inTok = new TransferFeeHelper(feeBps);
        outTok = new PlainToken();
        maker = vm.addr(MAKER_KEY);
        filler = address(0xF12);
        desk = new FernhollowIntentFiller(address(inTok), address(outTok), maker, 1000 ether);
        outTok.mint(maker, 5000 ether);
        vm.prank(maker);
        desk.depositOutput(3000 ether);
        inTok.mint(filler, 5000 ether);
        vm.deal(filler, 2 ether);
        vm.prank(filler);
        desk.bond{value: 1 ether}();
    }

    function _digestOf(uint256 inAmt, uint256 outAmt, uint256 nonce, uint64 deadline) private view returns (bytes32) {
        return keccak256(
            abi.encode(
                block.chainid,
                address(desk),
                maker,
                address(inTok),
                address(outTok),
                inAmt,
                outAmt,
                nonce,
                deadline
            )
        );
    }

    function _sign(uint256 inAmt, uint256 outAmt, uint256 nonce, uint64 deadline) private {
        bytes32 digest = _digestOf(inAmt, outAmt, nonce, deadline);
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (sigV, sigR, sigS) = vm.sign(MAKER_KEY, ethSigned);
    }

    function testPayoutNeverExceedsMeasuredInput() external {
        _setup(1000);
        uint64 deadline = uint64(block.timestamp + 1 days);
        _sign(1000 ether, 500 ether, 0, deadline);
        vm.prank(filler);
        desk.fill(1000 ether, 500 ether, 0, deadline, 1000 ether, sigV, sigR, sigS);
        uint256 received = inTok.balanceOf(address(desk));
        require(received == 900 ether, "measured input");
        uint256 cap = (received * 500 ether) / 1000 ether;
        require(outTok.balanceOf(filler) <= cap, "paid beyond measured input");
        require(outTok.balanceOf(filler) == 448.65 ether, "exact net payout");
        require(desk.filledInput(_digestOf(1000 ether, 500 ether, 0, deadline)) == 900 ether, "credited input");
    }

    function testDigestCannotExceedSignedAmount() external {
        _setup(0);
        uint64 deadline = uint64(block.timestamp + 1 days);
        _sign(1000 ether, 500 ether, 0, deadline);
        vm.prank(filler);
        desk.fill(1000 ether, 500 ether, 0, deadline, 600 ether, sigV, sigR, sigS);
        vm.prank(filler);
        try desk.fill(1000 ether, 500 ether, 0, deadline, 500 ether, sigV, sigR, sigS) {
            revert("expected Overfill");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Overfill.selector)));
        }
        require(desk.filledInput(_digestOf(1000 ether, 500 ether, 0, deadline)) == 600 ether, "filled beyond signed amount");
        require(outTok.balanceOf(filler) == 299.1 ether, "payout beyond signed slice");
    }

    function testBondCoversFailedSettlement() external {
        _setup(10000);
        uint64 deadline = uint64(block.timestamp + 1 days);
        _sign(1000 ether, 500 ether, 0, deadline);
        uint256 makerBefore = maker.balance;
        vm.prank(filler);
        vm.expectEmit(false, true, false, true, address(desk));
        emit SettlementFailed(bytes32(0), filler, 1 ether);
        desk.fill(1000 ether, 500 ether, 0, deadline, 1000 ether, sigV, sigR, sigS);
        require(maker.balance == makerBefore + 1 ether, "bond not forwarded to maker");
        require(desk.bondOf(filler) == 0, "bond not cleared");
        require(outTok.balanceOf(filler) == 0, "output paid on failed settlement");
        require(desk.filledInput(_digestOf(1000 ether, 500 ether, 0, deadline)) == 0, "failed fill credited");
    }
}
