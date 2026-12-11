// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {DriftgateEpochBridge} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function warp(uint256 newTimestamp) external;
}

contract FunctionalDepositToken {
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

contract DriftgateEpochBridgeFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant RELAYER = address(0x1001);
    address private constant GUARDIAN = address(0x1002);
    address private constant NEW_RELAYER = address(0x1003);
    address private constant DEPOSITOR = address(0x2001);
    address private constant SECOND_DEPOSITOR = address(0x2002);
    address private constant RECIPIENT = address(0x3001);
    address private constant SECOND_RECIPIENT = address(0x3002);

    FunctionalDepositToken private token;
    DriftgateEpochBridge private bridge;

    event MintRequested(
        uint256 indexed requestId,
        address indexed depositor,
        address indexed recipient,
        uint256 requestedAmount,
        uint256 fundedAmount
    );
    event RequestRedirected(uint256 indexed requestId, address oldRecipient, address newRecipient);
    event MintExecuted(uint256 indexed requestId, address indexed recipient, uint256 amount, uint256 epochTotal);
    event ReturnRegistered(
        address indexed account,
        bytes32 indexed sourceReceiver,
        uint256 amount,
        uint256 totalBurned
    );
    event RelayerUpdated(address indexed previousRelayer, address indexed newRelayer);
    event BridgePaused(address indexed account);
    event BridgeUnpaused(address indexed account);

    function _deploy(uint256 feeBps, uint256 limit, uint64 length) private {
        token = new FunctionalDepositToken(feeBps);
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

    function _assertPending(
        uint256 requestId,
        address expectedDepositor,
        address expectedRecipient,
        uint256 expectedRequested,
        uint256 expectedFunded
    ) private view {
        (address depositor, address recipient, uint256 requested, uint256 funded, bool executed) =
            bridge.requestDetails(requestId);
        require(depositor == expectedDepositor, "depositor mismatch");
        require(recipient == expectedRecipient, "recipient mismatch");
        require(requested == expectedRequested && funded == expectedFunded, "amount mismatch");
        require(!executed, "request already executed");
    }

    function _assertExecuted(uint256 requestId, address expectedRecipient, uint256 expectedFunded) private view {
        (, address recipient, , uint256 funded, bool executed) = bridge.requestDetails(requestId);
        require(executed, "request not executed");
        require(recipient == expectedRecipient && funded == expectedFunded, "execution mismatch");
    }

    function testRequestRecordsFundingAndEmits() external {
        _deploy(0, 1000, 100);
        token.mint(DEPOSITOR, 200);
        vm.prank(DEPOSITOR);
        token.approve(address(bridge), 200);

        vm.expectEmit(true, true, true, true, address(bridge));
        emit MintRequested(1, DEPOSITOR, RECIPIENT, 120, 120);
        vm.prank(DEPOSITOR);
        uint256 requestId = bridge.requestMint(RECIPIENT, 120);

        require(requestId == 1 && bridge.nextRequestId() == 2);
        _assertPending(requestId, DEPOSITOR, RECIPIENT, 120, 120);
        require(token.balanceOf(address(bridge)) == 120);
        require(token.balanceOf(DEPOSITOR) == 80);
        require(bridge.depositToken() == address(token));
        require(bridge.relayer() == RELAYER && bridge.guardian() == GUARDIAN);
        require(bridge.epochLimit() == 1000 && bridge.epochLength() == 100);
        require(!bridge.isPaused() && bridge.totalSupply() == 0);
    }

    function testDepositorRedirectThenRelayerExecutionEmits() external {
        _deploy(0, 500, 100);
        uint256 requestId = _request(DEPOSITOR, RECIPIENT, 120);

        vm.expectEmit(true, false, false, true, address(bridge));
        emit RequestRedirected(requestId, RECIPIENT, SECOND_RECIPIENT);
        vm.prank(DEPOSITOR);
        bridge.redirectRequest(requestId, SECOND_RECIPIENT);

        vm.expectEmit(true, true, false, true, address(bridge));
        emit MintExecuted(requestId, SECOND_RECIPIENT, 120, 120);
        _execute(requestId);

        _assertExecuted(requestId, SECOND_RECIPIENT, 120);
        require(bridge.bridgeBalanceOf(RECIPIENT) == 0);
        require(bridge.bridgeBalanceOf(SECOND_RECIPIENT) == 120);
        require(bridge.recipientMinted(SECOND_RECIPIENT) == 120);
        require(bridge.totalSupply() == 120 && bridge.epochMinted() == 120);
    }

    function testMultipleDepositorsAndRecipientsAccumulateIndependently() external {
        _deploy(0, 500, 100);
        uint256 first = _request(DEPOSITOR, RECIPIENT, 40);
        uint256 second = _request(SECOND_DEPOSITOR, SECOND_RECIPIENT, 60);

        _execute(first);
        _execute(second);

        require(bridge.nextRequestId() == 3);
        require(bridge.bridgeBalanceOf(RECIPIENT) == 40);
        require(bridge.bridgeBalanceOf(SECOND_RECIPIENT) == 60);
        require(bridge.recipientMinted(RECIPIENT) == 40);
        require(bridge.recipientMinted(SECOND_RECIPIENT) == 60);
        require(bridge.epochMinted() == 100 && bridge.totalSupply() == 100);
    }

    function testExactEpochLimitSucceedsAndNextMintStaysPending() external {
        _deploy(0, 100, 100);
        uint256 first = _request(DEPOSITOR, RECIPIENT, 100);
        uint256 second = _request(SECOND_DEPOSITOR, SECOND_RECIPIENT, 1);
        _execute(first);

        vm.prank(RELAYER);
        try bridge.executeMint(second) {
            revert("expected EpochLimitExceeded");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.EpochLimitExceeded.selector);
        }

        _assertPending(second, SECOND_DEPOSITOR, SECOND_RECIPIENT, 1, 1);
        require(bridge.epochMinted() == 100 && bridge.totalSupply() == 100);
        require(token.balanceOf(address(bridge)) == 101);
    }

    function testReturnBurnUpdatesSupplyAndLedgerWithoutChangingEpoch() external {
        _deploy(0, 500, 100);
        uint256 requestId = _request(DEPOSITOR, RECIPIENT, 200);
        _execute(requestId);

        vm.expectEmit(true, true, false, true, address(bridge));
        emit ReturnRegistered(RECIPIENT, bytes32("return-route"), 80, 80);
        vm.prank(RECIPIENT);
        bridge.burnForReturn(80, bytes32("return-route"));

        require(bridge.totalSupply() == 120);
        require(bridge.bridgeBalanceOf(RECIPIENT) == 120);
        require(bridge.returnBurned(RECIPIENT) == 80);
        require(bridge.recipientMinted(RECIPIENT) == 200);
        require(bridge.epochMinted() == 200);

        vm.prank(RECIPIENT);
        try bridge.burnForReturn(121, bytes32("return-route")) {
            revert("expected InsufficientBridgeBalance");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.InsufficientBridgeBalance.selector);
        }

        vm.prank(RECIPIENT);
        try bridge.burnForReturn(0, bytes32("return-route")) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.ZeroAmount.selector);
        }
    }

    function testGuardianPauseStopsProcessingAndUnpauseResumes() external {
        _deploy(0, 500, 100);
        uint256 requestId = _request(DEPOSITOR, RECIPIENT, 50);

        vm.expectEmit(true, false, false, true, address(bridge));
        emit BridgePaused(GUARDIAN);
        vm.prank(GUARDIAN);
        bridge.pause();
        require(bridge.isPaused());

        vm.prank(GUARDIAN);
        try bridge.pause() {
            revert("expected AlreadyPaused");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.AlreadyPaused.selector);
        }

        vm.prank(RELAYER);
        try bridge.executeMint(requestId) {
            revert("expected Paused");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.Paused.selector);
        }

        vm.prank(SECOND_DEPOSITOR);
        try bridge.requestMint(SECOND_RECIPIENT, 1) {
            revert("expected Paused");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.Paused.selector);
        }

        vm.prank(RECIPIENT);
        try bridge.burnForReturn(1, bytes32("paused")) {
            revert("expected Paused");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.Paused.selector);
        }

        vm.expectEmit(true, false, false, true, address(bridge));
        emit BridgeUnpaused(GUARDIAN);
        vm.prank(GUARDIAN);
        bridge.unpause();

        vm.prank(GUARDIAN);
        try bridge.unpause() {
            revert("expected NotPaused");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.NotPaused.selector);
        }

        _execute(requestId);
        require(!bridge.isPaused() && bridge.totalSupply() == 50);
    }

    function testRelayerRotationTransfersExecutionAuthority() external {
        _deploy(0, 500, 100);
        uint256 requestId = _request(DEPOSITOR, RECIPIENT, 70);

        vm.expectEmit(true, true, false, true, address(bridge));
        emit RelayerUpdated(RELAYER, NEW_RELAYER);
        vm.prank(RELAYER);
        bridge.rotateRelayer(NEW_RELAYER);
        require(bridge.relayer() == NEW_RELAYER);

        vm.prank(RELAYER);
        try bridge.executeMint(requestId) {
            revert("expected NotRelayer");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.NotRelayer.selector);
        }

        vm.prank(NEW_RELAYER);
        bridge.executeMint(requestId);
        require(bridge.bridgeBalanceOf(RECIPIENT) == 70);

        vm.prank(NEW_RELAYER);
        try bridge.rotateRelayer(GUARDIAN) {
            revert("expected RoleOverlap");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.RoleOverlap.selector);
        }

        vm.prank(NEW_RELAYER);
        try bridge.rotateRelayer(address(0)) {
            revert("expected ZeroAddress");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.ZeroAddress.selector);
        }
    }

    function testFeeAdjustedRequestMintsReceivedAmount() external {
        _deploy(1000, 1000, 100);
        uint256 requestId = _request(DEPOSITOR, RECIPIENT, 200);

        _assertPending(requestId, DEPOSITOR, RECIPIENT, 200, 180);
        require(token.balanceOf(address(bridge)) == 180);
        _execute(requestId);

        _assertExecuted(requestId, RECIPIENT, 180);
        require(bridge.totalSupply() == 180);
        require(bridge.bridgeBalanceOf(RECIPIENT) == 180);
        require(bridge.recipientMinted(RECIPIENT) == 180);
    }

    function testRolloverResetsTotalAndPreservesPendingAndOldBalances() external {
        _deploy(0, 100, 50);
        uint256 first = _request(DEPOSITOR, RECIPIENT, 80);
        _execute(first);
        uint256 second = _request(SECOND_DEPOSITOR, SECOND_RECIPIENT, 60);
        uint256 start = bridge.epochStart();

        vm.warp(start + 125);
        _execute(second);

        require(bridge.epochStart() == start + 100);
        require(bridge.epochMinted() == 60);
        require(bridge.totalSupply() == 140);
        require(bridge.bridgeBalanceOf(RECIPIENT) == 80);
        require(bridge.bridgeBalanceOf(SECOND_RECIPIENT) == 60);

        vm.prank(RECIPIENT);
        bridge.burnForReturn(20, bytes32("old-epoch"));
        require(bridge.totalSupply() == 120);
        require(bridge.returnBurned(RECIPIENT) == 20);
        require(bridge.epochMinted() == 60);
    }

    function testValidationUnknownRequestAndDoubleExecutionRevert() external {
        _deploy(0, 100, 100);

        vm.prank(DEPOSITOR);
        try bridge.requestMint(RECIPIENT, 0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.ZeroAmount.selector);
        }

        vm.prank(DEPOSITOR);
        try bridge.requestMint(address(0), 1) {
            revert("expected ZeroAddress");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.ZeroAddress.selector);
        }

        vm.prank(RELAYER);
        try bridge.executeMint(1) {
            revert("expected UnknownRequest");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.UnknownRequest.selector);
        }

        uint256 requestId = _request(DEPOSITOR, RECIPIENT, 10);
        vm.prank(SECOND_DEPOSITOR);
        try bridge.redirectRequest(requestId, SECOND_RECIPIENT) {
            revert("expected NotRequester");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.NotRequester.selector);
        }

        _execute(requestId);
        vm.prank(RELAYER);
        try bridge.executeMint(requestId) {
            revert("expected RequestAlreadyExecuted");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.RequestAlreadyExecuted.selector);
        }

        vm.prank(DEPOSITOR);
        try bridge.redirectRequest(requestId, SECOND_RECIPIENT) {
            revert("expected RequestAlreadyExecuted");
        } catch (bytes memory reason) {
            _assertError(reason, IContract.RequestAlreadyExecuted.selector);
        }
    }
}
