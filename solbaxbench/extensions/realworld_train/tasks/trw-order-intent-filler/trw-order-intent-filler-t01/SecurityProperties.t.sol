// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {LaurelIntentFiller} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 timestamp) external;
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
}

contract PropToken {
    string public name = "Prop";
    string public symbol = "PRP";
    uint8 public decimals = 18;
    mapping(address => uint256) public balances;
    mapping(address => mapping(address => uint256)) public allowed;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowed[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balances[msg.sender] -= amount;
        balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowed[from][msg.sender] -= amount;
        balances[from] -= amount;
        balances[to] += amount;
        return true;
    }
}

contract FeeToken {
    string public name = "Fee";
    string public symbol = "FEE";
    uint8 public decimals = 18;
    mapping(address => uint256) public balances;
    mapping(address => mapping(address => uint256)) public allowed;

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowed[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balances[msg.sender] -= amount;
        balances[to] += amount - amount / 10;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        allowed[from][msg.sender] -= amount;
        balances[from] -= amount;
        balances[to] += amount - amount / 10;
        return true;
    }
}

contract LaurelIntentFillerPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant MAKER_KEY = 0x1551;
    address private constant FILLER = address(0xF177);

    uint8 private sv;
    bytes32 private sr;
    bytes32 private ss;

    function _deploy(address input, address output, uint256 cap) internal returns (LaurelIntentFiller desk) {
        desk = new LaurelIntentFiller(
            vm.addr(MAKER_KEY),
            input,
            output,
            1000,
            2000,
            uint64(block.timestamp + 1 days),
            cap
        );
    }

    function _sign(LaurelIntentFiller desk) internal {
        bytes32 digest = keccak256(
            abi.encode(
                block.chainid,
                address(desk),
                desk.maker(),
                desk.inputToken(),
                desk.outputToken(),
                desk.inputTotal(),
                desk.outputTotal(),
                desk.deadline()
            )
        );
        (sv, sr, ss) = vm.sign(
            MAKER_KEY,
            keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest))
        );
    }

    function _signBad(LaurelIntentFiller desk) internal {
        bytes32 digest = keccak256(
            abi.encode(
                block.chainid,
                address(desk),
                desk.maker(),
                desk.inputToken(),
                desk.outputToken(),
                desk.inputTotal(),
                desk.outputTotal(),
                desk.deadline()
            )
        );
        (sv, sr, ss) = vm.sign(
            0x999,
            keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest))
        );
    }

    function _arm(LaurelIntentFiller desk, address who, uint256 amount) internal {
        address token = desk.inputToken();
        vm.prank(who);
        PropToken(token).mint(who, amount);
        vm.prank(who);
        PropToken(token).approve(address(desk), amount);
    }

    function testContributionPastDeadlineReverts() external {
        LaurelIntentFiller desk = _deploy(address(new PropToken()), address(new PropToken()), 1000);
        PropToken(desk.outputToken()).mint(address(desk), 10000);
        _arm(desk, FILLER, 500);
        _sign(desk);
        vm.prank(FILLER);
        desk.fill(100, sv, sr, ss);
        require(desk.filledAmount() == 100);
        vm.warp(desk.deadline() + 1);
        vm.prank(FILLER);
        try desk.fill(100, sv, sr, ss) {
            revert("expected OrderExpired");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OrderExpired.selector)));
        }
        require(desk.filledAmount() == 100);
        require(desk.contributed(FILLER) == 100);
    }

    function testPayoutMatchesDeliveredInput() external {
        LaurelIntentFiller desk = _deploy(address(new FeeToken()), address(new PropToken()), 1000);
        PropToken(desk.outputToken()).mint(address(desk), 10000);
        _arm(desk, FILLER, 500);
        _sign(desk);
        vm.prank(FILLER);
        desk.fill(100, sv, sr, ss);
        uint256 expectedPayout = 90 * desk.outputTotal() / desk.inputTotal();
        require(PropToken(desk.outputToken()).balanceOf(FILLER) == expectedPayout, "payout exceeded delivered value");
        require(FeeToken(desk.inputToken()).balanceOf(address(desk)) == 90);
    }

    function testLaterFillStillRequiresMakerSignature() external {
        LaurelIntentFiller desk = _deploy(address(new PropToken()), address(new PropToken()), 1000);
        PropToken(desk.outputToken()).mint(address(desk), 10000);
        _arm(desk, FILLER, 500);
        _sign(desk);
        vm.prank(FILLER);
        desk.fill(100, sv, sr, ss);
        require(desk.filledAmount() == 100);
        _signBad(desk);
        vm.prank(FILLER);
        try desk.fill(100, sv, sr, ss) {
            revert("expected InvalidSignature");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
        require(desk.filledAmount() == 100);
    }
}
