// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {DriftgateEpochBridge} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function warp(uint256 newTimestamp) external;
}

contract PropertyDepositToken {
    uint256 private immutable feeBps;
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;

    constructor(uint256 feeBpsValue) {
        feeBps = feeBpsValue;
    }

    function mint(address to, uint256 amount) external {
        balances[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (balances[from] < amount || allowances[from][msg.sender] < amount) return false;
        balances[from] -= amount;
        allowances[from][msg.sender] -= amount;
        uint256 fee = (amount * feeBps) / 10000;
        balances[to] += amount - fee;
        return true;
    }
}

contract DriftgateEpochBridgePropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant RELAYER = address(0x1001);
    address private constant GUARDIAN = address(0x1002);
    address private constant DEPOSITOR = address(0x2001);
    address private constant SECOND_DEPOSITOR = address(0x2002);
    address private constant RECIPIENT = address(0x3001);
    address private constant SECOND_RECIPIENT = address(0x3002);

    PropertyDepositToken private token;
    DriftgateEpochBridge private bridge;

    function _deploy(uint256 feeBps, uint256 limit, uint64 length) private {
        token = new PropertyDepositToken(feeBps);
        bridge = new DriftgateEpochBridge(address(token), RELAYER, GUARDIAN, limit, length);
    }

    function _request(address depositor, address recipient, uint256 amount) private returns (uint256) {
        token.mint(depositor, amount);
        vm.prank(depositor);
        token.approve(address(bridge), amount);
        vm.prank(depositor);
        return bridge.requestMint(recipient, amount);
    }

    function _execute(uint256 requestId) private {
        vm.prank(RELAYER);
        bridge.executeMint(requestId);
    }

    function _assertError(bytes memory reason, bytes4 selector) private pure {
        require(
            keccak256(reason) == keccak256(abi.encodeWithSelector(selector)),
            "unexpected error"
        );
    }

    function testRoleSeparationAcrossPendingExecution() external {
        _deploy(0, 500, 100);
        uint256 requestId = _request(DEPOSITOR, RECIPIENT, 100);

        vm.prank(GUARDIAN);
        try bridge.executeMint(requestId) {
            revert("guardian executed a mint");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.NotRelayer.selector);
        }

        vm.prank(GUARDIAN);
        try bridge.rotateRelayer(SECOND_RECIPIENT) {
            revert("guardian changed relayer");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.NotRelayer.selector);
        }

        vm.prank(GUARDIAN);
        try bridge.redirectRequest(requestId, GUARDIAN) {
            revert("guardian redirected request");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.NotRequester.selector);
        }

        require(bridge.relayer() == RELAYER && bridge.totalSupply() == 0);

        vm.prank(RELAYER);
        try bridge.pause() {
            revert("relayer paused processing");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.NotGuardian.selector);
        }
        require(!bridge.isPaused(), "relayer changed pause state");

        vm.prank(GUARDIAN);
        bridge.pause();
        vm.prank(RELAYER);
        try bridge.unpause() {
            revert("relayer unpaused processing");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.NotGuardian.selector);
        }
        require(bridge.isPaused(), "relayer cleared pause state");

        vm.prank(GUARDIAN);
        bridge.unpause();
        _execute(requestId);
        require(bridge.totalSupply() == 100);
        require(bridge.bridgeBalanceOf(RECIPIENT) == 100);
    }

    function testNetFundingDrivesEpochAccountingAndRollover() external {
        _deploy(1000, 100, 50);
        uint256 first = _request(DEPOSITOR, RECIPIENT, 100);
        _execute(first);

        require(bridge.epochMinted() == 90, "epoch total differs from minted amount");
        require(bridge.totalSupply() == 90);
        require(token.balanceOf(address(bridge)) == 90);
        require(bridge.bridgeBalanceOf(RECIPIENT) == 90);

        uint256 second = _request(SECOND_DEPOSITOR, SECOND_RECIPIENT, 10);
        _execute(second);
        require(bridge.epochMinted() == 99 && bridge.totalSupply() == 99);
        require(bridge.bridgeBalanceOf(SECOND_RECIPIENT) == 9);

        first = _request(DEPOSITOR, RECIPIENT, 50);
        uint256 start = bridge.epochStart();
        vm.warp(start + 125);
        _execute(first);

        require(bridge.epochStart() == start + 100);
        require(bridge.epochMinted() == 45);
        require(bridge.totalSupply() == 144);
        require(bridge.bridgeBalanceOf(RECIPIENT) == 135);
        require(bridge.bridgeBalanceOf(SECOND_RECIPIENT) == 9);

        vm.prank(RECIPIENT);
        bridge.burnForReturn(30, bytes32("old-epoch"));
        require(bridge.totalSupply() == 114);
        require(bridge.returnBurned(RECIPIENT) == 30);
        require(bridge.bridgeBalanceOf(RECIPIENT) == 105);
        require(bridge.epochMinted() == 45);
    }
}
