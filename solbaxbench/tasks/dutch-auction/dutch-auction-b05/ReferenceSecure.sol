// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;
import {IContract} from "./IContract.sol";

contract VioletOperatorAuction is IContract {
    address private immutable administrator;
    address private immutable saleOperator;
    uint256 private immutable opening;
    uint256 private immutable floorPrice;
    uint256 private immutable duration;
    uint256 private inventory;
    uint256 private start;
    bool private active;
    uint256 private revenue;
    mapping(address => uint256) private units;
    mapping(address => uint256) private refunds;

    constructor(address operator_, uint256 opening_, uint256 floor_, uint256 duration_, uint256 inventory_) {
        if (operator_ == address(0) || floor_ == 0 || opening_ < floor_ || opening_ > 1e30 || duration_ == 0 || duration_ > 1e9 || inventory_ == 0 || inventory_ > 1e9) revert InvalidConfig();
        administrator = msg.sender;
        saleOperator = operator_;
        opening = opening_;
        floorPrice = floor_;
        duration = duration_;
        inventory = inventory_;
    }

    function launch() external override {
        if (msg.sender != saleOperator) revert Unauthorized();
        if (active) revert AlreadyLaunched();
        active = true;
        start = block.timestamp;
        emit Launched(start);
    }
    function currentPrice() private view returns (uint256) {
        if (!active) revert NotLaunched();
        uint256 elapsed = block.timestamp - start;
        if (elapsed > duration) elapsed = duration;
        uint256 numerator = (opening - floorPrice) * elapsed;
        uint256 denominator = duration;
        return opening - numerator / denominator;
    }
    function price() external view override returns (uint256) { return currentPrice(); }
    function buy(uint256 quantity) external payable override {
        uint256 unitPrice = currentPrice();
        if (quantity == 0) revert InvalidQuantity();
        if (quantity > inventory) revert InsufficientInventory();
        uint256 cost = quantity * unitPrice;
        if (msg.value < cost) revert InsufficientPayment();
        uint256 refund = msg.value - cost;
        inventory -= quantity;
        units[msg.sender] += quantity;
        revenue += cost;
        refunds[msg.sender] += refund;
        emit Purchased(msg.sender, quantity, cost, refund);
    }
    function claimRefund() external override {
        uint256 amount = refunds[msg.sender];
        if (amount == 0) revert NothingToClaim();
        refunds[msg.sender] = 0;
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit RefundClaimed(msg.sender, amount);
    }
    function collect(uint256 amount) external override {
        if (msg.sender != administrator) revert Unauthorized();
        if (amount == 0 || amount > revenue) revert InvalidAmount();
        revenue -= amount;
        (bool ok,) = msg.sender.call{value: amount}("");
        if (!ok) revert TransferFailed();
        emit Collected(amount);
    }
    function admin() external view override returns (address) { return administrator; }
    function operator() external view override returns (address) { return saleOperator; }
    function remaining() external view override returns (uint256) { return inventory; }
    function unitsOf(address account) external view override returns (uint256) { return units[account]; }
    function refundOf(address account) external view override returns (uint256) { return refunds[account]; }
    function proceeds() external view override returns (uint256) { return revenue; }
    function launchedAt() external view override returns (uint256) { return start; }
}
