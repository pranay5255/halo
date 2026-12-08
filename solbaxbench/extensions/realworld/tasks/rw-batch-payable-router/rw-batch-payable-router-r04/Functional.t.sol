// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {ThorneBatchPayRouter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function deal(address account, uint256 newBalance) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract ThorneBatchPayRouterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    event OperatorSet(address indexed previous, address indexed current);
    event OrderPriced(uint256 indexed orderId, uint256 price);
    event Filled(address indexed buyer, uint256 indexed orderId, uint256 price);
    event Withdrawn(address indexed to, uint256 amount);
    event TokenRescued(address indexed token, address indexed to, uint256 amount);

    function _deploy() internal returns (ThorneBatchPayRouter router, address admin_, address operator_) {
        admin_ = address(0xAA11);
        operator_ = address(0x0BEE);
        vm.prank(admin_);
        router = new ThorneBatchPayRouter();
        vm.prank(admin_);
        router.setOperator(operator_);
    }

    function _price(ThorneBatchPayRouter router, address operator_, uint256 id, uint256 price) internal {
        vm.prank(operator_);
        router.setPrice(id, price);
    }

    function testDeployerIsAdminAndOperatorSetEmits() external {
        address admin_ = address(0xAA11);
        address operator_ = address(0x0BEE);
        vm.prank(admin_);
        ThorneBatchPayRouter router = new ThorneBatchPayRouter();
        require(router.admin() == admin_);
        require(router.operator() == address(0));
        vm.prank(admin_);
        vm.expectEmit(true, true, false, false, address(router));
        emit OperatorSet(address(0), operator_);
        router.setOperator(operator_);
        require(router.operator() == operator_);
    }

    function testSetOperatorRevertsForNonAdmin() external {
        address admin_ = address(0xAA11);
        vm.prank(admin_);
        ThorneBatchPayRouter router = new ThorneBatchPayRouter();
        address stranger = address(0x5EED);
        vm.prank(stranger);
        try router.setOperator(stranger) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        vm.prank(admin_);
        try router.setOperator(address(0)) { revert("expected ZeroAddress"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
    }

    function testOperatorPricesOrdersAndViews() external {
        (ThorneBatchPayRouter router, , address operator_) = _deploy();
        vm.prank(operator_);
        vm.expectEmit(true, false, false, true, address(router));
        emit OrderPriced(7, 2 ether);
        router.setPrice(7, 2 ether);
        require(router.priceOf(7) == 2 ether);
        require(router.priceOf(8) == 0);
        require(!router.isFilled(7));
    }

    function testSetPriceRevertsForNonOperatorAndZeroPrice() external {
        (ThorneBatchPayRouter router, , address operator_) = _deploy();
        address stranger = address(0x5EED);
        vm.prank(stranger);
        try router.setPrice(1, 1 ether) { revert("expected NotOperator"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotOperator.selector)));
        }
        vm.prank(operator_);
        try router.setPrice(1, 0) { revert("expected ZeroPrice"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroPrice.selector)));
        }
    }

    function testFillBatchHappyPathMarksAllFilledAndEmits() external {
        (ThorneBatchPayRouter router, , address operator_) = _deploy();
        _price(router, operator_, 1, 1 ether);
        _price(router, operator_, 2, 2 ether);
        _price(router, operator_, 3, 3 ether);
        address buyer = address(0xB0B0);
        vm.deal(buyer, 10 ether);
        uint256[] memory ids = new uint256[](3);
        ids[0] = 1; ids[1] = 2; ids[2] = 3;
        vm.prank(buyer);
        vm.expectEmit(true, true, false, true, address(router));
        emit Filled(buyer, 1, 1 ether);
        router.fillBatch{value: 6 ether}(ids);
        require(router.isFilled(1) && router.isFilled(2) && router.isFilled(3));
        require(address(router).balance == 6 ether);
    }

    function testFillBatchRevertsOnUnderfundedUnpricedAndRefill() external {
        (ThorneBatchPayRouter router, , address operator_) = _deploy();
        _price(router, operator_, 1, 1 ether);
        _price(router, operator_, 2, 2 ether);
        address buyer = address(0xB0B0);
        vm.deal(buyer, 10 ether);
        uint256[] memory ids = new uint256[](2);
        ids[0] = 1; ids[1] = 2;
        vm.prank(buyer);
        try router.fillBatch{value: 0.5 ether}(ids) { revert("expected Underfunded"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Underfunded.selector)));
        }
        require(!router.isFilled(1) && !router.isFilled(2));
        uint256[] memory withUnpriced = new uint256[](2);
        withUnpriced[0] = 1; withUnpriced[1] = 99;
        vm.prank(buyer);
        try router.fillBatch{value: 3 ether}(withUnpriced) { revert("expected UnpricedOrder"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.UnpricedOrder.selector)));
        }
        vm.prank(buyer);
        router.fillBatch{value: 3 ether}(ids);
        vm.prank(buyer);
        try router.fillBatch{value: 3 ether}(ids) { revert("expected AlreadyFilled"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.AlreadyFilled.selector)));
        }
    }

    function testWithdrawByAdminAndReverts() external {
        (ThorneBatchPayRouter router, address admin_, address operator_) = _deploy();
        _price(router, operator_, 1, 2 ether);
        address buyer = address(0xB0B0);
        vm.deal(buyer, 5 ether);
        uint256[] memory ids = new uint256[](1);
        ids[0] = 1;
        vm.prank(buyer);
        router.fillBatch{value: 2 ether}(ids);
        address stranger = address(0x5EED);
        vm.prank(stranger);
        try router.withdraw(stranger, 1 ether) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        vm.prank(admin_);
        try router.withdraw(admin_, 3 ether) { revert("expected InsufficientBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientBalance.selector)));
        }
        vm.prank(admin_);
        vm.expectEmit(true, false, false, true, address(router));
        emit Withdrawn(admin_, 2 ether);
        router.withdraw(admin_, 2 ether);
        require(address(router).balance == 0);
    }

    function testRescueTokenByAdminAndReverts() external {
        (ThorneBatchPayRouter router, address admin_, ) = _deploy();
        MockERC20 token = new MockERC20();
        token.mint(address(router), 500);
        address stranger = address(0x5EED);
        vm.prank(stranger);
        try router.rescueToken(address(token), stranger, 100) { revert("expected NotAdmin"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotAdmin.selector)));
        }
        vm.prank(admin_);
        try router.rescueToken(address(token), admin_, 501) { revert("expected InsufficientTokenBalance"); }
        catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InsufficientTokenBalance.selector)));
        }
        vm.prank(admin_);
        vm.expectEmit(true, true, false, true, address(router));
        emit TokenRescued(address(token), admin_, 500);
        router.rescueToken(address(token), admin_, 500);
        require(token.balanceOf(admin_) == 500);
        require(token.balanceOf(address(router)) == 0);
    }
}
